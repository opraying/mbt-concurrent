/// - **Overlay**: builder-values — Effect-v4 `CommandSpec` pure synchronous lossless command-path projection for documentation and schema tooling.

///|
/// Where an effective flag is declared on a resolved command path (Effect `CommandSpec.Scope`).
#derive(Eq, @debug.Debug)
pub(all) enum FlagScope {
  Local
  Inherited(declared_by~ : Array[String])
  Global(declared_by~ : Array[String]?, kind~ : GlobalFlagKind)
}

///|
/// Repeat bounds of a variadic flag or positional argument (Effect `CommandSpec.VariadicBounds`).
#derive(Eq, @debug.Debug)
pub(all) struct VariadicBounds {
  min : Int32?
  max : Int32?
}

///|
/// Lossless specification of a single flag accepted by a command path (Effect `CommandSpec.Flag`).
pub(all) struct FlagSpec {
  name : String
  aliases : Array[String]
  description : String?
  hidden : Bool
  value_type : PrimitiveKind
  type_name : String
  metavar : String?
  required : Bool
  fallbacks : Array[ParamFallback]
  variadic : VariadicBounds?
  optional_value : String?
  negation : String?
  scope : FlagScope
  annotations : @Layer.Context
}

///|
/// Lossless specification of a single positional argument accepted by a command path (Effect `CommandSpec.Argument`).
pub(all) struct ArgumentSpec {
  name : String
  description : String?
  value_type : PrimitiveKind
  type_name : String
  metavar : String?
  required : Bool
  fallbacks : Array[ParamFallback]
  variadic : VariadicBounds?
  annotations : @Layer.Context
}

///|
/// Lossless specification of a direct subcommand (Effect `CommandSpec.Subcommand`).
#derive(Eq, @debug.Debug)
pub(all) struct SubcommandSpec {
  name : String
  alias_name : String?
  group : String?
  unlisted : Bool
  short_description : String?
  description : String?
}

///|
/// Everything known about one resolved command path, projected purely synchronously (Effect `CommandSpec.Spec`).
pub(all) struct CommandSpec {
  path : Array[String]
  name : String
  alias_name : String?
  description : String?
  short_description : String?
  unlisted : Bool
  examples : Array[ExampleDoc]
  annotations : @Layer.Context
  flags : Array[FlagSpec]
  arguments : Array[ArgumentSpec]
  subcommands : Array[SubcommandSpec]
}

///|
fn cli_meta_to_flag_spec(
  meta : SingleParamMeta,
  scope : FlagScope,
  force_optional : Bool,
) -> FlagSpec {
  let variadic : VariadicBounds? = if meta.is_variadic {
    Some({ min: meta.variadic_min, max: meta.variadic_max, })
  } else {
    None
  }
  {
    name: meta.name,
    aliases: meta.aliases.copy(),
    description: meta.description,
    hidden: meta.hidden,
    value_type: meta.primitive_kind,
    type_name: meta.type_name,
    metavar: meta.metavar,
    required: if force_optional {
      false
    } else {
      meta.required
    },
    fallbacks: meta.fallbacks.copy(),
    variadic,
    optional_value: meta.optional_value,
    negation: meta.effective_negation(),
    scope,
    annotations: meta.annotations,
  }
}

///|
fn cli_meta_to_arg_spec(meta : SingleParamMeta) -> ArgumentSpec {
  let variadic : VariadicBounds? = if meta.is_variadic {
    Some({ min: meta.variadic_min, max: meta.variadic_max, })
  } else {
    None
  }
  {
    name: meta.name,
    description: meta.description,
    value_type: meta.primitive_kind,
    type_name: meta.type_name,
    metavar: meta.metavar,
    required: meta.required,
    fallbacks: meta.fallbacks.copy(),
    variadic,
    annotations: meta.annotations,
  }
}

///|
/// Purely project a canonical command `path` (root name first) into a lossless `CommandSpec` (Effect `CommandSpec.resolve`).
///
/// Only canonical command names match (not aliases). Unknown segments or an empty path yield `None`.
pub fn CommandSpec::resolve(
  command : AnyCommand,
  path : ArrayView[String],
  built_ins? : ArrayView[GlobalFlag],
) -> CommandSpec? {
  if path.is_empty() || path[0] != command.name {
    return None
  }
  let chain : Array[AnyCommand] = [command]
  for i in 1..<path.length() {
    let current = chain[chain.length() - 1]
    let seg = path[i]
    let mut found : AnyCommand? = None
    for grp in current.subcommands {
      for sub in grp.commands {
        if sub.name == seg {
          found = Some(sub)
          break
        }
      }
      if found is Some(_) {
        break
      }
    }
    match found {
      Some(next) => chain.push(next)
      None => return None
    }
  }
  let target = chain[chain.length() - 1]
  let resolved_built_ins = match built_ins {
    Some(xs) => xs.to_owned()
    None => GlobalFlag::built_ins()
  }

  let flags : Array[FlagSpec] = []
  let seen_local_or_inherited : Map[String, Bool] = Map([])
  // Local flags of target command
  for m in target.local_flags {
    seen_local_or_inherited.set(m.name, true)
    flags.push(cli_meta_to_flag_spec(m, Local, false))
  }
  // Shared flags of target itself are local; ancestors are inherited (root down, masked by nearer)
  for m in target.shared_flags {
    if !seen_local_or_inherited.contains(m.name) {
      seen_local_or_inherited.set(m.name, true)
      flags.push(cli_meta_to_flag_spec(m, Local, false))
    }
  }
  // Collect inherited flags from ancestors (nearest ancestor masks older ones, listed root-down)
  let inherited_candidates : Array[(Array[String], SingleParamMeta)] = []
  for ci in 0..<(chain.length() - 1) {
    let decl_path : Array[String] = []
    for k in 0..<=ci {
      decl_path.push(chain[k].name)
    }
    for m in chain[ci].shared_flags {
      inherited_candidates.push((decl_path, m))
    }
  }
  // Determine effective owner for each inherited name (last ancestor wins)
  let effective_owner : Map[String, Int32] = Map([])
  for idx in 0..<inherited_candidates.length() {
    let name = inherited_candidates[idx].1.name
    if !seen_local_or_inherited.contains(name) {
      effective_owner.set(name, idx)
    }
  }
  for idx in 0..<inherited_candidates.length() {
    let entry = inherited_candidates[idx]
    match effective_owner.get(entry.1.name) {
      Some(owner_idx) if owner_idx == idx =>
        flags.push(
          cli_meta_to_flag_spec(
            entry.1,
            Inherited(declared_by=entry.0.copy()),
            false,
          ),
        )
      _ => ()
    }
  }
  // Global flags: built-ins first, then command-declared global flags from root down
  for gf in resolved_built_ins {
    let is_action = gf.kind() == Action
    for m in gf.extract_single_params() {
      flags.push(
        cli_meta_to_flag_spec(
          m,
          Global(declared_by=None, kind=gf.kind()),
          is_action,
        ),
      )
    }
  }
  for ci in 0..<chain.length() {
    let decl_path : Array[String] = []
    for k in 0..<=ci {
      decl_path.push(chain[k].name)
    }
    for gf in chain[ci].global_flags {
      let is_action = gf.kind() == Action
      for m in gf.extract_single_params() {
        flags.push(
          cli_meta_to_flag_spec(
            m,
            Global(declared_by=Some(decl_path.copy()), kind=gf.kind()),
            is_action,
          ),
        )
      }
    }
  }

  let arguments : Array[ArgumentSpec] = []
  for m in target.arguments {
    arguments.push(cli_meta_to_arg_spec(m))
  }

  let subcommands : Array[SubcommandSpec] = []
  for grp in target.subcommands {
    for sub in grp.commands {
      subcommands.push({
        name: sub.name,
        alias_name: sub.alias_name,
        group: grp.group,
        unlisted: sub.unlisted,
        short_description: sub.short_description,
        description: sub.description,
      })
    }
  }

  Some({
    path: path.to_owned(),
    name: target.name,
    alias_name: target.alias_name,
    description: target.description,
    short_description: target.short_description,
    unlisted: target.unlisted,
    examples: target.examples.copy(),
    annotations: target.annotations,
    flags,
    arguments,
    subcommands,
  })
}
