/// - **Overlay**: builder-values — Structured `HelpDoc` documentation model for CLI commands, flags, arguments, subcommands, and examples.

///|
/// Documentation for a command usage example (Effect `HelpDoc.ExampleDoc`).
#derive(Eq, @debug.Debug)
pub(all) struct ExampleDoc {
  command : String
  description : String?
}

///|
/// Construct an `ExampleDoc` entry.
pub fn ExampleDoc::make(command : String, description? : String) -> ExampleDoc {
  { command, description, }
}

///|
/// Documentation for a single command-line flag/option (Effect `HelpDoc.FlagDoc`).
#derive(Eq, @debug.Debug)
pub(all) struct FlagDoc {
  name : String
  aliases : Array[String]
  value_type : String
  description : String?
  required : Bool
}

///|
/// Construct a `FlagDoc` entry.
pub fn FlagDoc::make(
  name : String,
  aliases~ : ArrayView[String] = [],
  value_type~ : String = "string",
  description? : String,
  required~ : Bool = false,
) -> FlagDoc {
  { name, aliases: aliases.to_owned(), value_type, description, required, }
}

///|
/// Documentation for a single positional argument (Effect `HelpDoc.ArgDoc`).
#derive(Eq, @debug.Debug)
pub(all) struct ArgDoc {
  name : String
  value_type : String
  description : String?
  required : Bool
  variadic : Bool
}

///|
/// Construct an `ArgDoc` entry.
pub fn ArgDoc::make(
  name : String,
  value_type~ : String = "string",
  description? : String,
  required~ : Bool = true,
  variadic~ : Bool = false,
) -> ArgDoc {
  { name, value_type, description, required, variadic, }
}

///|
/// Documentation for a single subcommand (Effect `HelpDoc.SubcommandDoc`).
#derive(Eq, @debug.Debug)
pub(all) struct SubcommandDoc {
  name : String
  alias_name : String?
  short_description : String?
  description : String
}

///|
/// Construct a `SubcommandDoc` entry.
pub fn SubcommandDoc::make(
  name : String,
  alias_name? : String,
  short_description? : String,
  description~ : String = "",
) -> SubcommandDoc {
  { name, alias_name, short_description, description, }
}

///|
/// Grouped subcommands listed together in help output (Effect `HelpDoc.SubcommandGroupDoc`).
#derive(Eq, @debug.Debug)
pub(all) struct SubcommandGroupDoc {
  group : String?
  commands : Array[SubcommandDoc]
}

///|
/// Construct a `SubcommandGroupDoc` entry.
pub fn SubcommandGroupDoc::make(
  commands : ArrayView[SubcommandDoc],
  group? : String,
) -> SubcommandGroupDoc {
  { group, commands: commands.to_owned(), }
}

///|
/// Structured representation of help documentation for a command (Effect `HelpDoc.HelpDoc`).
pub(all) struct HelpDoc {
  description : String
  usage : String
  flags : Array[FlagDoc]
  inherited_flags : Array[FlagDoc]
  global_flags : Array[FlagDoc]
  global_flags_scope : Array[String]?
  command_path : Array[String]?
  annotations : @Layer.Context
  args : Array[ArgDoc]
  subcommands : Array[SubcommandGroupDoc]
  examples : Array[ExampleDoc]
}

///|
/// Construct a `HelpDoc` from its structured sections.
pub fn HelpDoc::make(
  usage~ : String,
  description~ : String = "",
  flags~ : ArrayView[FlagDoc] = [],
  inherited_flags~ : ArrayView[FlagDoc] = [],
  global_flags~ : ArrayView[FlagDoc] = [],
  global_flags_scope? : ArrayView[String],
  command_path? : ArrayView[String],
  annotations~ : @Layer.Context = @Layer.Context::empty(),
  args~ : ArrayView[ArgDoc] = [],
  subcommands~ : ArrayView[SubcommandGroupDoc] = [],
  examples~ : ArrayView[ExampleDoc] = [],
) -> HelpDoc {
  {
    description,
    usage,
    flags: flags.to_owned(),
    inherited_flags: inherited_flags.to_owned(),
    global_flags: global_flags.to_owned(),
    global_flags_scope: match global_flags_scope {
      Some(xs) => Some(xs.to_owned())
      None => None
    },
    command_path: match command_path {
      Some(xs) => Some(xs.to_owned())
      None => None
    },
    annotations,
    args: args.to_owned(),
    subcommands: subcommands.to_owned(),
    examples: examples.to_owned(),
  }
}

///|
/// Render this `HelpDoc` using the default `CliOutput` formatter.
pub fn HelpDoc::render(self : HelpDoc, colors~ : Bool = false) -> String {
  let formatter = CliOutput::default_formatter(colors~)
  (formatter.format_help_doc)(self)
}
