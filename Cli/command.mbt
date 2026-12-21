/// - **Overlay**: raii-async — Effect-v4 `Command[A]` builder, subcommand tree dispatch, shared/global flags, validation, help generation, and execution runner.

///|
/// Grouped subcommand collection attached to a parent command.
pub(all) struct SubcommandGroup {
  group : String?
  commands : Array[AnyCommand]
}

///|
/// Type-erased command node used for heterogeneous subcommand trees, `CommandSpec::resolve`, and `Completions::from_command`.
pub struct AnyCommand {
  name : String
  alias_name : String?
  description : String?
  short_description : String?
  unlisted : Bool
  examples : Array[ExampleDoc]
  annotations : @Layer.Context
  local_flags : Array[SingleParamMeta]
  shared_flags : Array[SingleParamMeta]
  global_flags : Array[GlobalFlag]
  arguments : Array[SingleParamMeta]
  subcommands : Array[SubcommandGroup]
  has_handler : Bool
  priv parse_shared_fn : async (ParsedArgs, @Layer.Context, CliEnv) -> @Concurrent.Outcome[
    @Layer.Context,
    CliError,
  ] noraise
  // Parses local params and runs validators, then calls before_handler (which
  // applies setting global flags) and, when run_handler is true, applies
  // providers and runs the handler.
  priv execute_fn : async (
    ParsedArgs,
    @Layer.Context,
    CliEnv,
    async (@Layer.Context) -> @Concurrent.Outcome[@Layer.Context, CliError],
    Bool,
  ) -> @Concurrent.Outcome[Unit, CliError] noraise
}

///|
priv struct SharedFlagBinding {
  metas : Array[SingleParamMeta]
  parse_into_ctx : async (ParsedArgs, @Layer.Context, CliEnv) -> @Concurrent.Outcome[
    @Layer.Context,
    CliError,
  ] noraise
}

///|
priv struct ContextProviderHook[A] {
  apply : async (A, @Layer.Context) -> @Concurrent.Outcome[
    @Layer.Context,
    CliError,
  ]
}

///|
/// Strongly-typed CLI command definition with parsed parameter payload `A` (Effect `Command`).
pub struct Command[A] {
  priv name : String
  priv alias_name : String?
  priv description : String?
  priv short_description : String?
  priv unlisted_flag : Bool
  priv examples : Array[ExampleDoc]
  priv annotations : @Layer.Context
  priv params : Param[A]
  priv shared_bindings : Array[SharedFlagBinding]
  priv global_flags : Array[GlobalFlag]
  priv subcommands : Array[SubcommandGroup]
  priv validators : Array[
    async (A, @Layer.Context) -> @Concurrent.Outcome[Unit, CliError],
  ]
  priv providers : Array[ContextProviderHook[A]]
  priv handler : (async (A, @Layer.Context) -> @Concurrent.Outcome[
    Unit,
    CliError,
  ])?
}

///|
/// Return the canonical name of this command.
pub fn[A] Command::name(self : Command[A]) -> String {
  self.name
}

///|
/// Return the optional description of this command.
pub fn[A] Command::description(self : Command[A]) -> String? {
  self.description
}

///|
/// Return the optional short description of this command.
pub fn[A] Command::short_description(self : Command[A]) -> String? {
  self.short_description
}

///|
/// Return the optional alias of this command.
pub fn[A] Command::alias_name(self : Command[A]) -> String? {
  self.alias_name
}

///|
/// Return whether this command is marked unlisted.
pub fn[A] Command::is_unlisted(self : Command[A]) -> Bool {
  self.unlisted_flag
}

///|
/// Construct a `Command[A]` with a name, parameter specification `params`, and optional handler (Effect `Command.make`).
pub fn[A] Command::make(
  name : String,
  params : Param[A],
  handler? : async (A, @Layer.Context) -> @Concurrent.Outcome[Unit, CliError],
) -> Command[A] {
  {
    name,
    alias_name: None,
    description: None,
    short_description: None,
    unlisted_flag: false,
    examples: [],
    annotations: @Layer.Context::empty(),
    params,
    shared_bindings: [],
    global_flags: [],
    subcommands: [],
    validators: [],
    providers: [],
    handler,
  }
}

///|
/// Construct a zero-parameter `Command[Unit]` with an optional handler.
pub fn Command::empty(
  name : String,
  handler? : async (Unit, @Layer.Context) -> @Concurrent.Outcome[Unit, CliError],
) -> Command[Unit] {
  Command::make(name, Param::succeed(()), handler?)
}

///|
/// Attach or replace the execution handler of this command (Effect `Command.withHandler`).
pub fn[A] Command::with_handler(
  self : Command[A],
  handler : async (A, @Layer.Context) -> @Concurrent.Outcome[Unit, CliError],
) -> Command[A] {
  { ..self, handler: Some(handler), }
}

///|
/// Add a validation hook run after parameter parsing and before the handler (Effect `Command.validate`).
pub fn[A] Command::validate(
  self : Command[A],
  validator : async (A, @Layer.Context) -> @Concurrent.Outcome[Unit, CliError],
) -> Command[A] {
  let next = self.validators.copy()
  next.push(validator)
  { ..self, validators: next, }
}

///|
/// Attach direct subcommands to this command, optionally under a help group heading (Effect `Command.withSubcommands`).
pub fn[A] Command::with_subcommands(
  self : Command[A],
  subcommands : ArrayView[AnyCommand],
  group? : String,
) -> Command[A] {
  let next = self.subcommands.copy()
  if !subcommands.is_empty() {
    next.push({ group, commands: subcommands.to_owned(), })
  }
  { ..self, subcommands: next, }
}

///|
/// Register shared flags parsed on this command and inherited by all descendants via `tag` in `@Layer.Context` (Effect `Command.withSharedFlags`).
pub fn[A, S] Command::with_shared_flags(
  self : Command[A],
  tag : @Layer.ServiceTag[S],
  params : Param[S],
) -> Command[A] {
  let binding : SharedFlagBinding = {
    metas: params.extract_single_params(),
    parse_into_ctx: (parsed, ctx, env) => {
      match params.parse(parsed, env~) {
        Success(v) => Success(ctx.add(tag, v))
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  }
  let next = self.shared_bindings.copy()
  next.push(binding)
  { ..self, shared_bindings: next, }
}

///|
/// Register custom global action or setting flags scoped to this command and its descendants (Effect `Command.withGlobalFlags`).
pub fn[A] Command::with_global_flags(
  self : Command[A],
  flags : ArrayView[GlobalFlag],
) -> Command[A] {
  let next = self.global_flags.copy()
  for f in flags {
    next.push(f)
  }
  { ..self, global_flags: next, }
}

///|
/// Set the command's full help description (Effect `Command.withDescription`).
pub fn[A] Command::with_description(
  self : Command[A],
  description : String,
) -> Command[A] {
  { ..self, description: Some(description), }
}

///|
/// Set the short description displayed in parent subcommand listings (Effect `Command.withShortDescription`).
pub fn[A] Command::with_short_description(
  self : Command[A],
  short_description : String,
) -> Command[A] {
  { ..self, short_description: Some(short_description), }
}

///|
/// Set a short alias for invoking this subcommand (Effect `Command.withAlias`).
pub fn[A] Command::with_alias(
  self : Command[A],
  alias_name : String,
) -> Command[A] {
  { ..self, alias_name: Some(alias_name), }
}

///|
/// Hide this command from parent help, shell completions, and unknown-subcommand suggestions (Effect `Command.unlisted`).
pub fn[A] Command::unlisted(
  self : Command[A],
  unlisted~ : Bool = true,
) -> Command[A] {
  { ..self, unlisted_flag: unlisted, }
}

///|
/// Attach a typed annotation to this command (Effect `Command.annotate`).
pub fn[A, S] Command::annotate(
  self : Command[A],
  tag : @Layer.ServiceTag[S],
  value : S,
) -> Command[A] {
  { ..self, annotations: self.annotations.add(tag, value), }
}

///|
/// Merge a `@Layer.Context` of annotations onto this command (Effect `Command.annotateMerge`).
pub fn[A] Command::annotate_merge(
  self : Command[A],
  annotations : @Layer.Context,
) -> Command[A] {
  { ..self, annotations: self.annotations.merge(annotations), }
}

///|
/// Attach usage examples displayed in help output (Effect `Command.withExamples`).
pub fn[A] Command::with_examples(
  self : Command[A],
  examples : ArrayView[ExampleDoc],
) -> Command[A] {
  let next = self.examples.copy()
  for ex in examples {
    next.push(ex)
  }
  { ..self, examples: next, }
}

///|
/// Scopes opened by `Command::provide` layers, stored in the handler context
/// until the leaf command finishes executing.
let cli_provider_scopes_tag : @Layer.ServiceTag[Array[@Async.AsyncScope]] = @Layer.ServiceTag::new(
  "Cli.Command.providerScopes",
)

///|
/// Close every scope recorded by `Command::provide`, most recent first.
async fn cli_close_provider_scopes(
  ctx : @Layer.Context,
  outcome : @Concurrent.Outcome[Unit, CliError],
) -> Unit noraise {
  guard ctx.get(cli_provider_scopes_tag) is Some(scopes) else { return }
  let status : @Concurrent.ExitStatus = match outcome {
    Success(_) => Succeeded
    Failure(e) | FailureWithCleanup(e, _) => Failed(e.message())
    Interrupted(r) | InterruptedWithCleanup(r, _) => Interrupted(r)
    Defect(d) => Defected(d)
  }
  let mut i = scopes.length()
  while i > 0 {
    i = i - 1
    ignore(scopes[i].close(status, 1000))
  }
}

///|
/// Build and merge a `@Layer.Layer[CliError]` into the handler context before execution (Effect `Command.provide`).
pub fn[A] Command::provide(
  self : Command[A],
  layer : @Layer.Layer[CliError],
) -> Command[A] {
  let next = self.providers.copy()
  next.push({
    apply: (_, ctx) => {
      let scope = @Async.AsyncScope::new()
      let mut scope_handled = false
      defer (if !scope_handled {
        @async.protect_from_cancel(() => {
          ignore(
            scope.close(
              @Concurrent.ExitStatus::Defected({
                message: "Command.provide aborted",
                location: "Command.provide",
              }),
              1000,
            ),
          )
        }) catch {
          _ => ()
        }
      })
      // Keep the layer's scoped resources alive until the leaf command
      // finishes; `execute_fn` closes the recorded scopes afterwards.
      let built = match
        @async.handle_cancellation(() => layer.build_scoped(scope, input=ctx)) {
        Some(exit) => exit
        None => {
          scope_handled = true
          ignore(
            scope.close(
              @Concurrent.ExitStatus::Interrupted(
                UserRequested("Command.provide cancelled"),
              ),
              1000,
            ),
          )
          return Interrupted(UserRequested("Command.provide cancelled"))
        }
      }
      match built {
        @Concurrent.Exit::ExitSuccess(built_ctx) => {
          scope_handled = true
          let scopes = ctx.get(cli_provider_scopes_tag).unwrap_or([]).copy()
          scopes.push(scope)
          Success(ctx.merge(built_ctx).add(cli_provider_scopes_tag, scopes))
        }
        @Concurrent.Exit::ExitFailure(cause) => {
          scope_handled = true
          let status = match cause.find_interrupt() {
            Some(reason) => @Concurrent.ExitStatus::Interrupted(reason)
            None => @Concurrent.ExitStatus::Failed("layer build failed")
          }
          ignore(scope.close(status, 1000))
          match cause.find_fail() {
            Some(err) => Failure(err)
            None =>
              match cause.find_interrupt() {
                Some(reason) => Interrupted(reason)
                None =>
                  Failure(
                    CliError::user_error(
                      "Layer build failed",
                      user_message=cause.pretty(),
                    ),
                  )
              }
          }
        }
      }
    },
  })
  { ..self, providers: next, }
}

///|
/// Synchronously compute and provide a service `S` into `@Layer.Context` before running the handler (Effect `Command.provideSync`).
pub fn[A, S] Command::provide_sync(
  self : Command[A],
  tag : @Layer.ServiceTag[S],
  build : (A, @Layer.Context) -> S,
) -> Command[A] {
  let next = self.providers.copy()
  next.push({ apply: (input, ctx) => Success(ctx.add(tag, build(input, ctx))), })
  { ..self, providers: next, }
}

///|
/// Asynchronously compute and provide a service `S` into `@Layer.Context` before running the handler (Effect `Command.provideEffect`).
#alias(provide_effect)
pub fn[A, S] Command::provide_async(
  self : Command[A],
  tag : @Layer.ServiceTag[S],
  build : async (A, @Layer.Context) -> @Concurrent.Outcome[S, CliError],
) -> Command[A] {
  let next = self.providers.copy()
  next.push({
    apply: (input, ctx) => {
      match build(input, ctx) {
        Success(svc) => Success(ctx.add(tag, svc))
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  })
  { ..self, providers: next, }
}

///|
/// Run a side-effecting async hook before executing the handler, discarding its unit result (Effect `Command.provideEffectDiscard`).
pub fn[A] Command::provide_effect_discard(
  self : Command[A],
  effect : async (A, @Layer.Context) -> @Concurrent.Outcome[Unit, CliError],
) -> Command[A] {
  let next = self.providers.copy()
  next.push({
    apply: (input, ctx) => {
      match effect(input, ctx) {
        Success(_) => Success(ctx)
        Failure(e) => Failure(e)
        FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    },
  })
  { ..self, providers: next, }
}

///|
/// Erase the input type parameter `A` so this command can be registered as a subcommand or inspected by `CommandSpec`/`Completions`.
pub fn[A] Command::erase(self : Command[A]) -> AnyCommand {
  let local_flags : Array[SingleParamMeta] = []
  let arguments : Array[SingleParamMeta] = []
  for m in self.params.extract_single_params() {
    match m.kind {
      Flag => local_flags.push(m)
      Argument => arguments.push(m)
    }
  }
  let shared_flags : Array[SingleParamMeta] = []
  for b in self.shared_bindings {
    for m in b.metas {
      shared_flags.push(m)
    }
  }
  let bindings = self.shared_bindings.copy()
  let params = self.params
  let validators = self.validators.copy()
  let providers = self.providers.copy()
  let handler = self.handler
  {
    name: self.name,
    alias_name: self.alias_name,
    description: self.description,
    short_description: self.short_description,
    unlisted: self.unlisted_flag,
    examples: self.examples.copy(),
    annotations: self.annotations,
    local_flags,
    shared_flags,
    global_flags: self.global_flags.copy(),
    arguments,
    subcommands: self.subcommands.copy(),
    has_handler: handler is Some(_),
    parse_shared_fn: (parsed, ctx, env) => {
      let mut acc = ctx
      for b in bindings {
        match (b.parse_into_ctx)(parsed, acc, env) {
          Success(next_ctx) => acc = next_ctx
          Failure(e) => return Failure(e)
          FailureWithCleanup(e, cs) => return FailureWithCleanup(e, cs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
        }
      }
      Success(acc)
    },
    execute_fn: (parsed, ctx, env, before_handler, run_handler) => {
      let outcome = cli_execute_body(
        params, validators, providers, handler, parsed, ctx, env, before_handler,
        run_handler,
      )
      // Release resources acquired by `Command::provide` only after the
      // handler (or a failing/cancelled provider) finished, LIFO.
      cli_close_provider_scopes(outcome.1, outcome.0)
      outcome.0
    },
  }
}

///|
async fn[A] cli_execute_body(
  params : Param[A],
  validators : Array[
    async (A, @Layer.Context) -> @Concurrent.Outcome[Unit, CliError],
  ],
  providers : Array[ContextProviderHook[A]],
  handler : (async (A, @Layer.Context) -> @Concurrent.Outcome[Unit, CliError])?,
  parsed : ParsedArgs,
  ctx : @Layer.Context,
  env : CliEnv,
  before_handler : async (@Layer.Context) -> @Concurrent.Outcome[
    @Layer.Context,
    CliError,
  ],
  run_handler : Bool,
) -> (@Concurrent.Outcome[Unit, CliError], @Layer.Context) noraise {
  let cursor = Ref(0)
  let parsed_res : @Concurrent.Outcome[A, CliError] = match
    (@async.handle_cancellation(() => (params.parse_fn)(parsed, cursor, env)) catch {
      err =>
        Some(
          Defect({ message: @debug.to_string(err), location: "Command.parse", }),
        )
    }) {
    Some(outcome) => outcome
    None => Interrupted(UserRequested("Command.parse cancelled"))
  }
  let value = match parsed_res {
    Success(v) => v
    Failure(e) => return (Failure(e), ctx)
    FailureWithCleanup(e, cs) => return (FailureWithCleanup(e, cs), ctx)
    Interrupted(r) => return (Interrupted(r), ctx)
    InterruptedWithCleanup(r, cs) => return (InterruptedWithCleanup(r, cs), ctx)
    Defect(d) => return (Defect(d), ctx)
  }
  if cursor.val < parsed.arguments.length() {
    let extra : Array[String] = []
    for idx in cursor.val..<parsed.arguments.length() {
      extra.push(parsed.arguments[idx])
    }
    return (Failure(CliError::unexpected_argument(extra[:])), ctx)
  }
  for v in validators {
    let v_res : @Concurrent.Outcome[Unit, CliError] = match
      (@async.handle_cancellation(() => v(value, ctx)) catch {
        err =>
          Some(
            Defect({
              message: @debug.to_string(err),
              location: "Command.validate",
            }),
          )
      }) {
      Some(outcome) => outcome
      None => Interrupted(UserRequested("Command.validate cancelled"))
    }
    match v_res {
      Success(_) => ()
      Failure(e) => return (Failure(e), ctx)
      FailureWithCleanup(e, cs) => return (FailureWithCleanup(e, cs), ctx)
      Interrupted(r) => return (Interrupted(r), ctx)
      InterruptedWithCleanup(r, cs) =>
        return (InterruptedWithCleanup(r, cs), ctx)
      Defect(d) => return (Defect(d), ctx)
    }
  }
  // Setting global flags (e.g. --log-level) are applied only after the
  // command's own params, shared flags and validators have been parsed, and
  // before providers and the handler run (Effect Command.runWith step 7).
  let hook_res : @Concurrent.Outcome[@Layer.Context, CliError] = match
    (@async.handle_cancellation(() => before_handler(ctx)) catch {
      err =>
        Some(
          Defect({
            message: @debug.to_string(err),
            location: "Command.globalSetting",
          }),
        )
    }) {
    Some(outcome) => outcome
    None => Interrupted(UserRequested("Command.globalSetting cancelled"))
  }
  let mut run_ctx = match hook_res {
    Success(next_ctx) => next_ctx
    Failure(e) => return (Failure(e), ctx)
    FailureWithCleanup(e, cs) => return (FailureWithCleanup(e, cs), ctx)
    Interrupted(r) => return (Interrupted(r), ctx)
    InterruptedWithCleanup(r, cs) => return (InterruptedWithCleanup(r, cs), ctx)
    Defect(d) => return (Defect(d), ctx)
  }
  if !run_handler {
    return (Success(()), run_ctx)
  }
  for p in providers {
    let p_res : @Concurrent.Outcome[@Layer.Context, CliError] = match
      (@async.handle_cancellation(() => (p.apply)(value, run_ctx)) catch {
        err =>
          Some(
            Defect({
              message: @debug.to_string(err),
              location: "Command.provide",
            }),
          )
      }) {
      Some(outcome) => outcome
      None => Interrupted(UserRequested("Command.provide cancelled"))
    }
    match p_res {
      Success(next_ctx) => run_ctx = next_ctx
      Failure(e) => return (Failure(e), run_ctx)
      FailureWithCleanup(e, cs) => return (FailureWithCleanup(e, cs), run_ctx)
      Interrupted(r) => return (Interrupted(r), run_ctx)
      InterruptedWithCleanup(r, cs) =>
        return (InterruptedWithCleanup(r, cs), run_ctx)
      Defect(d) => return (Defect(d), run_ctx)
    }
  }
  let result = match handler {
    Some(h) =>
      match
        (@async.handle_cancellation(() => h(value, run_ctx)) catch {
          err =>
            Some(
              Defect({
                message: @debug.to_string(err),
                location: "Command.handler",
              }),
            )
        }) {
        Some(outcome) => outcome
        None => Interrupted(UserRequested("Command.handler cancelled"))
      }
    None => Success(())
  }
  (result, run_ctx)
}

///|
fn cli_flag_spec_to_doc(fs : FlagSpec) -> FlagDoc {
  let base_type = match fs.metavar {
    Some(mv) if !mv.is_empty() => mv
    _ => fs.type_name
  }
  let type_label = match fs.optional_value {
    Some(_) => "[=\{base_type}]"
    None => base_type
  }
  // Effect appends the accepted choices to the description.
  let description = match fs.value_type {
    Choice(keys) if !keys.is_empty() => {
      let suffix = "(choices: \{cli_join_words(keys[:], ", ")})"
      match fs.description {
        Some(d) => Some("\{d} \{suffix}")
        None => Some(suffix)
      }
    }
    _ => fs.description
  }
  let aliases : Array[String] = []
  for al in fs.aliases {
    if al.length() == 1 {
      aliases.push("-\{al}")
    } else {
      aliases.push("--\{al}")
    }
  }
  {
    name: fs.name,
    aliases,
    value_type: type_label,
    description,
    required: fs.value_type != Boolean && fs.required,
  }
}

///|
fn cli_build_help_for_path(
  root : AnyCommand,
  command_path : ArrayView[String],
  built_ins : ArrayView[GlobalFlag],
) -> HelpDoc {
  let path = if command_path.is_empty() {
    [root.name]
  } else {
    command_path.to_owned()
  }
  let spec = match CommandSpec::resolve(root, path[:], built_ins~) {
    Some(s) => s
    None =>
      match CommandSpec::resolve(root, [root.name][:], built_ins~) {
        Some(s) => s
        None =>
          return HelpDoc::make(
            usage=cli_join_words(path[:], " "),
            command_path=path[:],
          )
      }
  }
  let local_flags : Array[FlagDoc] = []
  let inherited_flags : Array[FlagDoc] = []
  let global_flags : Array[FlagDoc] = []
  let mut global_scope : Array[String]? = Some([root.name])
  for f in spec.flags {
    if f.hidden {
      continue
    }
    let doc = cli_flag_spec_to_doc(f)
    match f.scope {
      Local => local_flags.push(doc)
      Inherited(..) => inherited_flags.push(doc)
      Global(declared_by~, ..) => {
        global_flags.push({ ..doc, required: false, })
        match declared_by {
          Some(scope) => global_scope = Some(scope)
          None => ()
        }
      }
    }
  }
  let args : Array[ArgDoc] = []
  for a in spec.arguments {
    let ty = match a.metavar {
      Some(mv) if !mv.is_empty() => mv
      _ => a.type_name
    }
    args.push({
      name: a.name,
      value_type: ty,
      description: a.description,
      required: a.required,
      variadic: a.variadic is Some(_),
    })
  }
  // Group visible subcommands preserving group order
  let group_order : Array[String] = []
  let ungrouped : Array[SubcommandDoc] = []
  let grouped_map : Map[String, Array[SubcommandDoc]] = Map([])
  for sub in spec.subcommands {
    if sub.unlisted {
      continue
    }
    let sdoc : SubcommandDoc = {
      name: sub.name,
      alias_name: sub.alias_name,
      short_description: sub.short_description,
      description: sub.description.unwrap_or(""),
    }
    match sub.group {
      Some(g) if !g.is_empty() =>
        match grouped_map.get(g) {
          Some(xs) => xs.push(sdoc)
          None => {
            group_order.push(g)
            grouped_map.set(g, [sdoc])
          }
        }
      _ => ungrouped.push(sdoc)
    }
  }
  let subcommand_groups : Array[SubcommandGroupDoc] = []
  if !ungrouped.is_empty() {
    subcommand_groups.push({ group: None, commands: ungrouped, })
  }
  for g in group_order {
    match grouped_map.get(g) {
      Some(xs) if !xs.is_empty() =>
        subcommand_groups.push({ group: Some(g), commands: xs, })
      _ => ()
    }
  }
  // Usage as Effect builds it: `path [<subcommand>] [flags] <arg> [<opt>] <many...>`.
  let usage_parts : Array[String] = [cli_join_words(spec.path[:], " ")]
  if !subcommand_groups.is_empty() {
    usage_parts.push("<subcommand>")
  }
  usage_parts.push("[flags]")
  for a in args {
    let arg_name = if a.variadic { "<\{a.name}...>" } else { "<\{a.name}>" }
    usage_parts.push(if a.required { arg_name } else { "[\{arg_name}]" })
  }
  {
    description: spec.description.unwrap_or(""),
    usage: cli_join_words(usage_parts[:], " "),
    flags: local_flags,
    inherited_flags,
    global_flags,
    global_flags_scope: global_scope,
    command_path: Some(spec.path),
    annotations: spec.annotations,
    args,
    subcommands: subcommand_groups,
    examples: spec.examples,
  }
}

///|
/// Build a structured `HelpDoc` for this command (or a subcommand path under it).
pub fn[A] Command::help_doc(
  self : Command[A],
  command_path? : ArrayView[String],
  built_ins? : ArrayView[GlobalFlag],
) -> HelpDoc {
  let erased = self.erase()
  let path = match command_path {
    Some(xs) => xs.to_owned()
    None => [self.name]
  }
  let bis = match built_ins {
    Some(xs) => xs.to_owned()
    None => GlobalFlag::built_ins()
  }
  cli_build_help_for_path(erased, path[:], bis[:])
}

///|
async fn cli_resolve_env(
  ctx : @Layer.Context,
  config_provider : @Config.ConfigProvider?,
) -> CliEnv noraise {
  let stdio = ctx.get(@Platform.Stdio::tag())
  let terminal = ctx.get(@Platform.Terminal::tag())
  let file_system = ctx.get(@Platform.FileSystem::tag())
  let path = ctx.get(@Platform.Path::tag())
  let provider = match config_provider {
    Some(p) => p
    None => @Config.ConfigProvider::from_env()
  }
  let capabilities = match ctx.get(terminal_capabilities_tag) {
    Some(caps) => caps
    None =>
      match stdio {
        Some(s) => {
          let in_tty = match s.stdin_is_terminal() {
            Success(b) => b
            _ => false
          }
          let out_tty = match s.stdout_is_terminal() {
            Success(b) => b
            _ => false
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
          let term = match
            provider.load(@Config.Config::string("TERM").option()) {
            Ok(v) => v
            Err(_) => None
          }
          TerminalCapabilities::detect(
            no_color?,
            force_color?,
            term?,
            stdin_is_terminal=in_tty,
            stdout_is_terminal=out_tty,
          )
        }
        None => TerminalCapabilities::make(can_prompt=terminal is Some(_))
      }
  }
  let theme = match ctx.get(prompt_theme_tag) {
    Some(t) => t
    None => Prompt::make_theme(colors=capabilities.can_color)
  }
  {
    file_system,
    path,
    stdio,
    terminal,
    config_provider: provider,
    capabilities,
    theme,
  }
}

///|
/// Run this command against explicit `args` (excluding argv[0]), handling built-in global flags,
/// help/error presentation, validation, and subcommand dispatch (Effect `Command.runWith`).
#alias(run_with)
pub async fn[A] Command::run_with_args(
  self : Command[A],
  args : ArrayView[String],
  version~ : String,
  context~ : @Layer.Context = @Layer.Context::empty(),
  config_provider? : @Config.ConfigProvider,
) -> @Concurrent.Outcome[Unit, CliError] noraise {
  if @async.is_being_cancelled() {
    return Interrupted(UserRequested("Command.run_with_args cancelled"))
  }
  let erased = self.erase()
  let cli_cfg = match context.get(cli_config_tag) {
    Some(c) => c
    None => CliConfig::defaults()
  }
  let presenter = match context.get(cli_presenter_tag) {
    Some(p) => p
    None => CliOutput::default_presenter()
  }
  let env = cli_resolve_env(context, config_provider)
  let ctx0 = if context.has(terminal_capabilities_tag) {
    context
  } else {
    context.add(terminal_capabilities_tag, env.capabilities)
  }
  let resolved = cli_resolve_invocation(erased, args, cli_cfg.built_ins[:])

  // 0. Eagerly report structural DuplicateOption errors on shared flags vs child flags.
  if !resolved.duplicate_errors.is_empty() {
    let help_doc = cli_build_help_for_path(
      erased,
      resolved.command_path[:],
      cli_cfg.built_ins[:],
    )
    (presenter.present)(
      InvalidInvocation(
        command_path=resolved.command_path,
        help_doc~,
        errors=resolved.duplicate_errors,
      ),
      ctx0,
    )
    return Failure(
      CliError::show_help(
        resolved.command_path[:],
        errors=resolved.duplicate_errors[:],
      ),
    )
  }

  if !resolved.global_errors.is_empty() {
    let all_errs : Array[CliError] = resolved.global_errors.copy()
    for e in resolved.errors {
      all_errs.push(e)
    }
    let help_doc = cli_build_help_for_path(
      erased,
      resolved.command_path[:],
      cli_cfg.built_ins[:],
    )
    (presenter.present)(
      InvalidInvocation(
        command_path=resolved.command_path,
        help_doc~,
        errors=all_errs,
      ),
      ctx0,
    )
    return Failure(
      CliError::show_help(resolved.command_path[:], errors=all_errs[:]),
    )
  }

  let global_parsed_args : ParsedArgs = {
    flags: resolved.global_flag_values,
    arguments: [],
  }

  // 1. Evaluate Action global flags first (e.g. --help, --version, --wizard, --completions) in precedence order.
  let hctx : GlobalFlagHandlerContext = {
    command: erased,
    command_path: resolved.command_path,
    version,
    built_ins: cli_cfg.built_ins,
    context: ctx0,
  }
  for gf in resolved.global_flags {
    if gf.kind() == Action {
      match (gf.run_action)(global_parsed_args, env, hctx) {
        Success(true) => {
          if gf.id() == "wizard" {
            match env.terminal {
              Some(term) =>
                match
                  cli_run_wizard_from_chain(
                    resolved.chain[:],
                    term,
                    theme=env.theme,
                  ) {
                  Success(wiz) => {
                    let preview_parts : Array[String] = [erased.name]
                    for da in wiz.display_args {
                      preview_parts.push(da)
                    }
                    cli_write_out(
                      ctx0,
                      "Command ready\n  $ \{cli_join_words(preview_parts[:], " ")}",
                    )
                    match
                      Prompt::confirm("Run this command?", initial=true).run(
                        term,
                        theme=env.theme,
                      ) {
                      Success(true) =>
                        return self.run_with_args(
                          wiz.args[:],
                          version~,
                          context~,
                          config_provider?,
                        )
                      Success(false) => return Success(())
                      Failure(_) => {
                        cli_write_out(ctx0, "Wizard cancelled.")
                        return Success(())
                      }
                      FailureWithCleanup(_, _) => {
                        cli_write_out(ctx0, "Wizard cancelled.")
                        return Success(())
                      }
                      Interrupted(r) => return Interrupted(r)
                      InterruptedWithCleanup(r, cs) =>
                        return InterruptedWithCleanup(r, cs)
                      Defect(d) => return Defect(d)
                    }
                  }
                  Failure(_) | FailureWithCleanup(_, _) => {
                    cli_write_out(ctx0, "Wizard cancelled.")
                    return Success(())
                  }
                  Interrupted(r) => return Interrupted(r)
                  InterruptedWithCleanup(r, cs) =>
                    return InterruptedWithCleanup(r, cs)
                  Defect(d) => return Defect(d)
                }
              None => {
                let errs = [
                  CliError::validation_error(
                    "Wizard mode requires an interactive terminal",
                  ),
                ]
                let help_doc = cli_build_help_for_path(
                  erased,
                  resolved.command_path[:],
                  cli_cfg.built_ins[:],
                )
                (presenter.present)(
                  InvalidInvocation(
                    command_path=resolved.command_path,
                    help_doc~,
                    errors=errs,
                  ),
                  ctx0,
                )
                return Failure(
                  CliError::show_help(resolved.command_path[:], errors=errs[:]),
                )
              }
            }
          }
          return Success(())
        }
        Success(false) => ()
        Failure(err) => {
          let errs = [err]
          let help_doc = cli_build_help_for_path(
            erased,
            resolved.command_path[:],
            cli_cfg.built_ins[:],
          )
          (presenter.present)(
            InvalidInvocation(
              command_path=resolved.command_path,
              help_doc~,
              errors=errs,
            ),
            ctx0,
          )
          return Failure(
            CliError::show_help(resolved.command_path[:], errors=errs[:]),
          )
        }
        FailureWithCleanup(err, cs) => return FailureWithCleanup(err, cs)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
        Defect(d) => return Defect(d)
      }
    }
  }

  // 2. Report any lexer/parser errors (unrecognized options, missing flag values, unknown subcommand, invalid negated flag).
  if !resolved.errors.is_empty() {
    let help_doc = cli_build_help_for_path(
      erased,
      resolved.command_path[:],
      cli_cfg.built_ins[:],
    )
    (presenter.present)(
      InvalidInvocation(
        command_path=resolved.command_path,
        help_doc~,
        errors=resolved.errors,
      ),
      ctx0,
    )
    return Failure(
      CliError::show_help(resolved.command_path[:], errors=resolved.errors[:]),
    )
  }

  let mut run_ctx = ctx0
  let last_idx = resolved.chain.length() - 1
  let target = resolved.chain[last_idx]

  // 3. Parse shared flags from root down to target using each level's flag map.
  for idx in 0..<resolved.chain.length() {
    let level_parsed : ParsedArgs = {
      flags: resolved.chain_flags[idx],
      arguments: [],
    }
    match (resolved.chain[idx].parse_shared_fn)(level_parsed, run_ctx, env) {
      Success(next_ctx) => run_ctx = next_ctx
      Failure(err) => {
        let errs = [err]
        let help_doc = cli_build_help_for_path(
          erased,
          resolved.command_path[:],
          cli_cfg.built_ins[:],
        )
        (presenter.present)(
          InvalidInvocation(
            command_path=resolved.command_path,
            help_doc~,
            errors=errs,
          ),
          run_ctx,
        )
        return Failure(
          CliError::show_help(resolved.command_path[:], errors=errs[:]),
        )
      }
      FailureWithCleanup(e, cs) => return FailureWithCleanup(e, cs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
      Defect(d) => return Defect(d)
    }
  }

  // 4. Apply Setting global flags (e.g. --log-level) into context. Effect does
  // this only after the command's own params, shared flags and validators
  // (Command.runWith steps 6-7), so it runs from inside execute_fn once those
  // have succeeded.
  let settings_flags = resolved.global_flags
  let settings_args = global_parsed_args
  let settings_env = env
  let apply_settings : async (@Layer.Context) -> @Concurrent.Outcome[
    @Layer.Context,
    CliError,
  ] = ctx => {
    let mut acc = ctx
    for gf in settings_flags {
      if gf.kind() == Setting {
        match (gf.apply_setting)(settings_args, settings_env, acc) {
          Success(next_ctx) => acc = next_ctx
          Failure(err) => return Failure(err)
          FailureWithCleanup(e, cs) => return FailureWithCleanup(e, cs)
          Interrupted(r) => return Interrupted(r)
          InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
          Defect(d) => return Defect(d)
        }
      }
    }
    Success(acc)
  }

  // 5. Parse local params, run validators, apply setting global flags, apply
  // providers, and execute handler (or stop after settings when the selected
  // leaf command has no handler).
  let leaf_parsed : ParsedArgs = {
    flags: resolved.chain_flags[last_idx],
    arguments: resolved.arguments,
  }
  match
    (target.execute_fn)(
      leaf_parsed,
      run_ctx,
      env,
      apply_settings,
      target.has_handler,
    ) {
    Success(_) =>
      if !target.has_handler {
        // 6. The selected leaf command has no handler: present implicit help.
        let help_doc = cli_build_help_for_path(
          erased,
          resolved.command_path[:],
          cli_cfg.built_ins[:],
        )
        (presenter.present)(
          Help(reason=Implicit, command_path=resolved.command_path, help_doc~),
          run_ctx,
        )
        Failure(CliError::show_help(resolved.command_path[:]))
      } else {
        Success(())
      }
    Failure(UserError(..) as uerr) => {
      let formatter = cli_resolve_formatter(run_ctx)
      cli_write_err(run_ctx, (formatter.format_error)(uerr))
      Failure(uerr)
    }
    Failure(ShowHelp(..) as sh) => Failure(sh)
    Failure(parse_or_val_err) => {
      let errs = [parse_or_val_err]
      let help_doc = cli_build_help_for_path(
        erased,
        resolved.command_path[:],
        cli_cfg.built_ins[:],
      )
      (presenter.present)(
        InvalidInvocation(
          command_path=resolved.command_path,
          help_doc~,
          errors=errs,
        ),
        run_ctx,
      )
      Failure(CliError::show_help(resolved.command_path[:], errors=errs[:]))
    }
    FailureWithCleanup(e, cs) => FailureWithCleanup(e, cs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
    Defect(d) => Defect(d)
  }
}

///|
/// Run this command using argv obtained from `@Platform.Stdio` in `context` (or `@env.args()`),
/// skipping the executable name at index 0 when present (Effect `Command.run`).
pub async fn[A] Command::run(
  self : Command[A],
  version~ : String,
  context~ : @Layer.Context = @Layer.Context::empty(),
  config_provider? : @Config.ConfigProvider,
) -> @Concurrent.Outcome[Unit, CliError] noraise {
  let raw_args : Array[String] = match context.get(@Platform.Stdio::tag()) {
    Some(stdio) =>
      match stdio.args() {
        Success(xs) => xs
        _ => []
      }
    None => {
      let env_args = @env.args()
      if env_args.length() > 1 {
        let rest : Array[String] = []
        for i in 1..<env_args.length() {
          rest.push(env_args[i])
        }
        rest
      } else {
        []
      }
    }
  }
  self.run_with_args(raw_args[:], version~, context~, config_provider?)
}

///|
/// Result of `Command::wizard_result`, carrying executable `args` alongside masked `display_args` with secrets redacted.
#derive(Eq, @debug.Debug)
pub(all) struct WizardResult {
  args : Array[String]
  display_args : Array[String]
}

///|
async fn cli_wizard_prompt_single(
  meta : SingleParamMeta,
  terminal : @Platform.Terminal,
  theme : PromptTheme,
) -> @Concurrent.Outcome[(String, String), @Platform.QuitError] noraise {
  let label = match meta.kind {
    Flag => "--\{meta.name}"
    Argument => "<\{meta.name}>"
  }
  match meta.primitive_kind {
    Boolean =>
      match
        Prompt::confirm("Enable \{label}?", initial=false).run(terminal, theme~) {
        Success(b) => {
          let s = if b { "true" } else { "false" }
          Success((s, s))
        }
        Failure(q) => Failure(q)
        FailureWithCleanup(q, cs) => FailureWithCleanup(q, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    Choice(keys) if !keys.is_empty() => {
      let choices : Array[PromptChoice[String]] = Array(capacity=keys.length())
      for k in keys {
        choices.push(PromptChoice::make(k, k))
      }
      match
        Prompt::select("Select \{label}", choices[:]).run(terminal, theme~) {
        Success(v) => Success((v, v))
        Failure(q) => Failure(q)
        FailureWithCleanup(q, cs) => FailureWithCleanup(q, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    }
    Redacted =>
      match Prompt::password("Value for \{label}").run(terminal, theme~) {
        Success(red) => Success((red.value(), "<redacted>"))
        Failure(q) => Failure(q)
        FailureWithCleanup(q, cs) => FailureWithCleanup(q, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    Int =>
      match Prompt::integer("Value for \{label}").run(terminal, theme~) {
        Success(n) => {
          let s = n.to_string()
          Success((s, s))
        }
        Failure(q) => Failure(q)
        FailureWithCleanup(q, cs) => FailureWithCleanup(q, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    Finite =>
      match Prompt::float("Value for \{label}").run(terminal, theme~) {
        Success(d) => {
          let s = d.to_string()
          Success((s, s))
        }
        Failure(q) => Failure(q)
        FailureWithCleanup(q, cs) => FailureWithCleanup(q, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    Date =>
      match Prompt::date("Value for \{label}").run(terminal, theme~) {
        Success(d) => Success((d, d))
        Failure(q) => Failure(q)
        FailureWithCleanup(q, cs) => FailureWithCleanup(q, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
    _ =>
      match Prompt::text("Value for \{label}").run(terminal, theme~) {
        Success(s) => Success((s, s))
        Failure(q) => Failure(q)
        FailureWithCleanup(q, cs) => FailureWithCleanup(q, cs)
        Interrupted(r) => Interrupted(r)
        InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
        Defect(d) => Defect(d)
      }
  }
}

///|
async fn cli_wizard_prompt_flag(
  f : SingleParamMeta,
  terminal : @Platform.Terminal,
  theme : PromptTheme,
  args : Array[String],
  display_args : Array[String],
) -> @Concurrent.Outcome[Unit, @Platform.QuitError] noraise {
  if f.hidden {
    return Success(())
  }
  if f.primitive_kind == Boolean && !f.is_variadic {
    match
      Prompt::confirm("Enable --\{f.name}?", initial=false).run(
        terminal,
        theme~,
      ) {
      Success(true) => {
        args.push("--\{f.name}")
        display_args.push("--\{f.name}")
        return Success(())
      }
      Success(false) => {
        if f.required {
          args.push("--\{f.name}")
          args.push("false")
          display_args.push("--\{f.name}")
          display_args.push("false")
        }
        return Success(())
      }
      Failure(q) => return Failure(q)
      FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
      Defect(d) => return Defect(d)
    }
  }
  if !f.required {
    match
      Prompt::confirm("Set --\{f.name}?", initial=false).run(terminal, theme~) {
      Success(true) => ()
      Success(false) => return Success(())
      Failure(q) => return Failure(q)
      FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
      Defect(d) => return Defect(d)
    }
  }
  let count : Int32 = if f.is_variadic {
    let min_v = f.variadic_min.unwrap_or(0)
    match
      Prompt::integer("Count for --\{f.name}", min=min_v, max?=f.variadic_max).run(
        terminal,
        theme~,
      ) {
      Success(n) => n
      Failure(q) => return Failure(q)
      FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
      Defect(d) => return Defect(d)
    }
  } else {
    1
  }
  for _ in 0..<count {
    match cli_wizard_prompt_single(f, terminal, theme) {
      Success((raw_val, disp_val)) => {
        let needs_inline = f.optional_value is Some(_) ||
          (raw_val.has_prefix("-") && raw_val.length() > 1)
        if needs_inline {
          args.push("--\{f.name}=\{raw_val}")
          display_args.push("--\{f.name}=\{disp_val}")
        } else {
          args.push("--\{f.name}")
          args.push(raw_val)
          display_args.push("--\{f.name}")
          display_args.push(disp_val)
        }
      }
      Failure(q) => return Failure(q)
      FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
      Defect(d) => return Defect(d)
    }
  }
  Success(())
}

///|
async fn cli_wizard_prompt_arg(
  a : SingleParamMeta,
  terminal : @Platform.Terminal,
  theme : PromptTheme,
  arg_vals : Array[String],
  arg_displays : Array[String],
) -> @Concurrent.Outcome[Unit, @Platform.QuitError] noraise {
  if !a.required {
    match
      Prompt::confirm("Set <\{a.name}>?", initial=false).run(terminal, theme~) {
      Success(true) => ()
      Success(false) => return Success(())
      Failure(q) => return Failure(q)
      FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
      Defect(d) => return Defect(d)
    }
  }
  let count : Int32 = if a.is_variadic {
    let min_v = a.variadic_min.unwrap_or(0)
    match
      Prompt::integer("Count for <\{a.name}>", min=min_v, max?=a.variadic_max).run(
        terminal,
        theme~,
      ) {
      Success(n) => n
      Failure(q) => return Failure(q)
      FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
      Defect(d) => return Defect(d)
    }
  } else {
    1
  }
  for _ in 0..<count {
    match cli_wizard_prompt_single(a, terminal, theme) {
      Success((raw_val, disp_val)) => {
        arg_vals.push(raw_val)
        arg_displays.push(disp_val)
      }
      Failure(q) => return Failure(q)
      FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
      Defect(d) => return Defect(d)
    }
  }
  Success(())
}

///|
async fn cli_run_wizard_from_chain(
  start_chain : ArrayView[AnyCommand],
  terminal : @Platform.Terminal,
  theme~ : PromptTheme = Prompt::make_theme(),
) -> @Concurrent.Outcome[WizardResult, @Platform.QuitError] noraise {
  let args : Array[String] = []
  let display_args : Array[String] = []
  if start_chain.is_empty() {
    return Success({ args, display_args, })
  }
  // Prompt ancestor shared_flags along the pre-selected prefix (e.g. `app sub --wizard`).
  for idx in 0..<(start_chain.length() - 1) {
    let anc = start_chain[idx]
    for sf in anc.shared_flags {
      match cli_wizard_prompt_flag(sf, terminal, theme, args, display_args) {
        Success(_) => ()
        Failure(q) => return Failure(q)
        FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
        Defect(d) => return Defect(d)
      }
    }
    let next_sub = start_chain[idx + 1]
    args.push(next_sub.name)
    display_args.push(next_sub.name)
  }
  let mut current = start_chain[start_chain.length() - 1]
  // Descend through visible subcommands, prompting each level's shared_flags before selecting its child.
  while cli_has_subcommands(current) {
    let choices : Array[PromptChoice[AnyCommand]] = []
    for grp in current.subcommands {
      for sub in grp.commands {
        if !sub.unlisted {
          let desc = match sub.short_description {
            Some(sd) => Some(sd)
            None => sub.description
          }
          choices.push(PromptChoice::make(sub.name, sub, description?=desc))
        }
      }
    }
    if choices.is_empty() {
      break
    }
    for sf in current.shared_flags {
      match cli_wizard_prompt_flag(sf, terminal, theme, args, display_args) {
        Success(_) => ()
        Failure(q) => return Failure(q)
        FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
        Defect(d) => return Defect(d)
      }
    }
    let pick = Prompt::select(
      "Choose a subcommand for \{current.name}",
      choices[:],
    )
    match pick.run(terminal, theme~) {
      Success(next_cmd) => {
        args.push(next_cmd.name)
        display_args.push(next_cmd.name)
        current = next_cmd
      }
      Failure(q) => return Failure(q)
      FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
      Defect(d) => return Defect(d)
    }
  }
  // At leaf command: prompt leaf shared_flags and local_flags (deduplicated by name).
  let prompted : Map[String, Bool] = Map([])
  for sf in current.shared_flags {
    if !prompted.contains(sf.name) {
      prompted.set(sf.name, true)
      match cli_wizard_prompt_flag(sf, terminal, theme, args, display_args) {
        Success(_) => ()
        Failure(q) => return Failure(q)
        FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
        Defect(d) => return Defect(d)
      }
    }
  }
  for f in current.local_flags {
    if !prompted.contains(f.name) {
      prompted.set(f.name, true)
      match cli_wizard_prompt_flag(f, terminal, theme, args, display_args) {
        Success(_) => ()
        Failure(q) => return Failure(q)
        FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
        Interrupted(r) => return Interrupted(r)
        InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
        Defect(d) => return Defect(d)
      }
    }
  }
  // Prompt positional arguments, prefixing with `--` so positional values cannot bind to preceding flags.
  let arg_vals : Array[String] = []
  let arg_displays : Array[String] = []
  for a in current.arguments {
    match cli_wizard_prompt_arg(a, terminal, theme, arg_vals, arg_displays) {
      Success(_) => ()
      Failure(q) => return Failure(q)
      FailureWithCleanup(q, cs) => return FailureWithCleanup(q, cs)
      Interrupted(r) => return Interrupted(r)
      InterruptedWithCleanup(r, cs) => return InterruptedWithCleanup(r, cs)
      Defect(d) => return Defect(d)
    }
  }
  if !arg_vals.is_empty() {
    args.push("--")
    display_args.push("--")
    for v in arg_vals {
      args.push(v)
    }
    for dv in arg_displays {
      display_args.push(dv)
    }
  }
  Success({ args, display_args, })
}

///|
/// Run an interactive wizard prompt over `@Platform.Terminal`, returning both executable `args` and masked `display_args`.
pub async fn[A] Command::wizard_result(
  self : Command[A],
  terminal : @Platform.Terminal,
  theme~ : PromptTheme = Prompt::make_theme(),
) -> @Concurrent.Outcome[WizardResult, @Platform.QuitError] noraise {
  cli_run_wizard_from_chain([self.erase()][:], terminal, theme~)
}

///|
/// Run an interactive wizard prompt over `@Platform.Terminal` to select a subcommand and fill parameters (Effect `Command.wizard`).
pub async fn[A] Command::wizard(
  self : Command[A],
  terminal : @Platform.Terminal,
  theme~ : PromptTheme = Prompt::make_theme(),
) -> @Concurrent.Outcome[Array[String], @Platform.QuitError] noraise {
  match self.wizard_result(terminal, theme~) {
    Success(res) => Success(res.args)
    Failure(q) => Failure(q)
    FailureWithCleanup(q, cs) => FailureWithCleanup(q, cs)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, cs) => InterruptedWithCleanup(r, cs)
    Defect(d) => Defect(d)
  }
}
