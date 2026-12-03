/// - **Overlay**: builder-values — Schema from SDL (graphql-js `buildSchema`, with SDL validation and type extensions), resolver wiring, and `print_schema`.

///|
/// Resolvers and runtime behaviour attached to an SDL schema: field
/// resolvers, subscription sources, custom scalars, enum internal values and
/// abstract type resolution.
pub struct Resolvers {
  priv fields : Map[String, Resolver]
  priv subscriptions : Map[String, SubscribeFn]
  priv scalars : Map[String, ScalarType]
  priv enum_values : Map[String, Json]
  priv type_resolvers : Map[String, TypeResolver]
  priv is_type_of : Map[String, (Json, ResolveInfo) -> Bool]
  priv complexity : Map[String, Int32]
}

///|
/// No resolvers: every field reads the parent property of its name.
pub fn Resolvers::new() -> Resolvers {
  {
    fields: Map([]),
    subscriptions: Map([]),
    scalars: Map([]),
    enum_values: Map([]),
    type_resolvers: Map([]),
    is_type_of: Map([]),
    complexity: Map([]),
  }
}

///|
/// Resolve `type_name.field_name` with `resolve`.
pub fn Resolvers::field(
  self : Resolvers,
  type_name : String,
  field_name : String,
  resolve : Resolver,
) -> Resolvers {
  self.fields[type_name + "." + field_name] = resolve
  self
}

///|
/// The event source of the subscription field `type_name.field_name`.
pub fn Resolvers::subscription(
  self : Resolvers,
  type_name : String,
  field_name : String,
  subscribe : SubscribeFn,
) -> Resolvers {
  self.subscriptions[type_name + "." + field_name] = subscribe
  self
}

///|
/// Coercion functions for the SDL scalar of the same name.
pub fn Resolvers::scalar(self : Resolvers, scalar : ScalarType) -> Resolvers {
  self.scalars[scalar.name] = scalar
  self
}

///|
/// The internal value of the enum value `type_name.value_name` (the name as
/// a string by default).
pub fn Resolvers::enum_value(
  self : Resolvers,
  type_name : String,
  value_name : String,
  value : Json,
) -> Resolvers {
  self.enum_values[type_name + "." + value_name] = value
  self
}

///|
/// Concrete type resolution for the interface or union `type_name`.
pub fn Resolvers::type_resolver(
  self : Resolvers,
  type_name : String,
  resolve_type : TypeResolver,
) -> Resolvers {
  self.type_resolvers[type_name] = resolve_type
  self
}

///|
/// An `isTypeOf` check for the object type `type_name`.
pub fn Resolvers::is_type_of(
  self : Resolvers,
  type_name : String,
  check : (Json, ResolveInfo) -> Bool,
) -> Resolvers {
  self.is_type_of[type_name] = check
  self
}

///|
/// The cost of `type_name.field_name` for the complexity limit (default 1).
pub fn Resolvers::complexity(
  self : Resolvers,
  type_name : String,
  field_name : String,
  cost : Int32,
) -> Resolvers {
  self.complexity[type_name + "." + field_name] = cost
  self
}

///|
/// The SDL validation rules (graphql-js `specifiedSDLRules`).
fn sdl_rules(ctx : Ctx) -> Array[Rule] {
  [
    lone_schema_definition_rule(ctx),
    unique_operation_types_rule(ctx),
    unique_type_names_rule(ctx),
    unique_enum_value_names_rule(ctx),
    unique_field_definition_names_rule(ctx),
    unique_argument_definition_names_rule(ctx),
    unique_directive_names_rule(ctx),
    known_type_names_rule(ctx),
    known_directives_rule(ctx),
    unique_directives_per_location_rule(ctx),
    possible_type_extensions_rule(ctx),
    known_argument_names_on_directives_rule(ctx),
    unique_argument_names_rule(ctx),
    unique_input_field_names_rule(ctx),
    provided_required_arguments_on_directives_rule(ctx),
  ]
}

///|
fn lone_schema_definition_rule(ctx : Ctx) -> Rule {
  let count = [0]
  rule(enter=n => {
    if n is SchemaDefinition(s) && !s.extension {
      if count[0] > 0 {
        ctx.report("Must provide only one schema definition.", [s.loc])
      }
      count[0] += 1
    }
    true
  })
}

///|
fn unique_operation_types_rule(ctx : Ctx) -> Rule {
  let defined : Map[String, OperationTypeDefinitionNode] = Map([])
  rule(enter=n => {
    guard n is SchemaDefinition(s) else { return true }
    for ot in s.operation_types {
      let op = ot.operation.keyword()
      match defined.get(op) {
        Some(prev) =>
          ctx.report("There can be only one \{op} type in schema.", [
            prev.loc,
            ot.loc,
          ])
        None => defined[op] = ot
      }
    }
    false
  })
}

///|
fn unique_type_names_rule(ctx : Ctx) -> Rule {
  let known : Map[String, NameNode] = Map([])
  rule(enter=n => {
    guard n is TypeDefinition(t) && !t.extension else { return true }
    match known.get(t.name.value) {
      Some(prev) =>
        ctx.report("There can be only one type named \"\{t.name.value}\".", [
          prev.loc,
          t.name.loc,
        ])
      None => known[t.name.value] = t.name
    }
    false
  })
}

///|
fn unique_enum_value_names_rule(ctx : Ctx) -> Rule {
  let known : Map[String, Map[String, NameNode]] = Map([])
  rule(enter=n => {
    guard n is TypeDefinition(t) && t.kind is Enum else { return true }
    let names = match known.get(t.name.value) {
      Some(m) => m
      None => {
        let m = Map([])
        known[t.name.value] = m
        m
      }
    }
    for v in t.values {
      match names.get(v.name.value) {
        Some(prev) =>
          ctx.report(
            "Enum value \"\{t.name.value}.\{v.name.value}\" can only be defined once.",
            [prev.loc, v.name.loc],
          )
        None => names[v.name.value] = v.name
      }
    }
    false
  })
}

///|
fn unique_field_definition_names_rule(ctx : Ctx) -> Rule {
  let known : Map[String, Map[String, NameNode]] = Map([])
  rule(enter=n => {
    guard n is TypeDefinition(t) && t.kind is (Object | Interface | InputObject) else {
      return true
    }
    let names = match known.get(t.name.value) {
      Some(m) => m
      None => {
        let m = Map([])
        known[t.name.value] = m
        m
      }
    }
    let field_names = if t.kind is InputObject {
      t.input_fields.map(f => f.name)
    } else {
      t.fields.map(f => f.name)
    }
    for name in field_names {
      match names.get(name.value) {
        Some(prev) =>
          ctx.report(
            "Field \"\{t.name.value}.\{name.value}\" can only be defined once.",
            [prev.loc, name.loc],
          )
        None => names[name.value] = name
      }
    }
    false
  })
}

///|
fn unique_argument_definition_names_rule(ctx : Ctx) -> Rule {
  let check = (parent : String, args : Array[InputValueDefinitionNode]) => {
    for g in group_by(args, a => a.name.value) {
      if g.1.length() > 1 {
        ctx.report(
          "Argument \"\{parent}(\{g.0}:)\" can only be defined once.",
          g.1.map(a => a.name.loc),
        )
      }
    }
  }
  rule(enter=n => {
    match n {
      DirectiveDefinition(d) => {
        check("@" + d.name.value, d.arguments)
        false
      }
      TypeDefinition(t) if t.kind is (Object | Interface) => {
        for f in t.fields {
          check(t.name.value + "." + f.name.value, f.arguments)
        }
        false
      }
      _ => true
    }
  })
}

///|
fn unique_directive_names_rule(ctx : Ctx) -> Rule {
  let known : Map[String, NameNode] = Map([])
  rule(enter=n => {
    guard n is DirectiveDefinition(d) else { return true }
    match known.get(d.name.value) {
      Some(prev) =>
        ctx.report(
          "There can be only one directive named \"@\{d.name.value}\".",
          [prev.loc, d.name.loc],
        )
      None => known[d.name.value] = d.name
    }
    false
  })
}

///|
fn possible_type_extensions_rule(ctx : Ctx) -> Rule {
  let defined : Map[String, TypeDefinitionNode] = Map([])
  for d in ctx.doc.definitions {
    if d is Type(t) && !t.extension {
      defined[t.name.value] = t
    }
  }
  rule(enter=n => {
    guard n is TypeDefinition(t) && t.extension else { return true }
    let name = t.name.value
    match defined.get(name) {
      Some(def) =>
        if def.kind != t.kind {
          let kind_str = match t.kind {
            Scalar => "scalar"
            Object => "object"
            Interface => "interface"
            Union => "union"
            Enum => "enum"
            InputObject => "input object"
          }
          ctx.report("Cannot extend non-\{kind_str} type \"\{name}\".", [
            def.loc,
            t.loc,
          ])
        }
      None => {
        let all = []
        for k, _ in defined {
          all.push(k)
        }
        ctx.report(
          "Cannot extend type \"\{name}\" because it is not defined." +
          did_you_mean(suggestion_list(name, all)),
          [t.name.loc],
        )
      }
    }
    true
  })
}

///|
/// Validate an SDL document (graphql-js `validateSDL` without a schema to
/// extend).
pub fn validate_sdl(document : DocumentNode) -> Array[GraphQLError] {
  let ctx = Ctx::new(None, document, 2147483647, false)
  ctx.run(sdl_rules(ctx))
  ctx.errors
}

///|
fn deprecation_reason(directives : Array[DirectiveNode]) -> String? {
  guard directives.iter().find_first(d => d.name.value == "deprecated")
    is Some(d) else {
    return None
  }
  match d.arguments.iter().find_first(a => a.name.value == "reason") {
    Some({ value: String(s, ..), .. }) => Some(s)
    Some({ value: Null(..), .. }) => None
    _ => Some(default_deprecation_reason)
  }
}

///|
fn specified_by_url(directives : Array[DirectiveNode]) -> String? {
  guard directives.iter().find_first(d => d.name.value == "specifiedBy")
    is Some(d) else {
    return None
  }
  match d.arguments.iter().find_first(a => a.name.value == "url") {
    Some({ value: String(s, ..), .. }) => Some(s)
    _ => None
  }
}

///|
fn description_of(d : StringValueNode?) -> String? {
  d.map(s => s.value)
}

///|
priv struct SdlBuilder {
  type_defs : Map[String, Bool]
  resolvers : Resolvers
}

///|
fn SdlBuilder::type_ref(
  self : SdlBuilder,
  t : TypeNode,
) -> TypeRef raise GraphQLException {
  let name = t.named().value
  if !self.type_defs.contains(name) &&
    !is_specified_scalar(name) &&
    !is_introspection_type(name) {
    raise gql_error("Unknown type: \"\{name}\".")
  }
  TypeRef::from_ast(t)
}

///|
fn SdlBuilder::input_values(
  self : SdlBuilder,
  nodes : Array[InputValueDefinitionNode],
) -> Array[InputValueDef] raise GraphQLException {
  let out : Array[InputValueDef] = []
  for n in nodes {
    let def = InputValueDef::make(
      n.name.value,
      self.type_ref(n.type_),
      description?=description_of(n.description),
      deprecation_reason?=deprecation_reason(n.directives),
    )
    match out.search_by(x => x.name == def.name) {
      Some(i) => out[i] = def
      None => out.push(def)
    }
  }
  out
}

///|
fn SdlBuilder::fields(
  self : SdlBuilder,
  type_name : String,
  nodes : Array[TypeDefinitionNode],
) -> Array[FieldDef] raise GraphQLException {
  let out : Array[FieldDef] = []
  for node in nodes {
    for f in node.fields {
      let key = type_name + "." + f.name.value
      let def = FieldDef::make(
        f.name.value,
        self.type_ref(f.type_),
        description?=description_of(f.description),
        args=self.input_values(f.arguments),
        resolve?=self.resolvers.fields.get(key),
        subscribe?=self.resolvers.subscriptions.get(key),
        deprecation_reason?=deprecation_reason(f.directives),
        complexity?=self.resolvers.complexity.get(key),
      )
      match out.search_by(x => x.name == def.name) {
        Some(i) => out[i] = def
        None => out.push(def)
      }
    }
  }
  out
}

///|
fn SdlBuilder::build_type(
  self : SdlBuilder,
  node : TypeDefinitionNode,
  extensions : Array[TypeDefinitionNode],
) -> NamedType raise GraphQLException {
  let name = node.name.value
  let all = [node] + extensions
  let description = description_of(node.description)
  match node.kind {
    Object => {
      let interfaces = []
      for n in all {
        for i in n.interfaces {
          ignore(self.type_ref(Named(i, loc=i.loc)))
          interfaces.push(i.value)
        }
      }
      Object({
        name,
        description,
        fields: self.fields(name, all),
        interfaces,
        is_type_of: self.resolvers.is_type_of.get(name),
      })
    }
    Interface => {
      let interfaces = []
      for n in all {
        for i in n.interfaces {
          ignore(self.type_ref(Named(i, loc=i.loc)))
          interfaces.push(i.value)
        }
      }
      Interface({
        name,
        description,
        fields: self.fields(name, all),
        interfaces,
        resolve_type: self.resolvers.type_resolvers.get(name),
      })
    }
    Union => {
      let types = []
      for n in all {
        for t in n.types {
          ignore(self.type_ref(Named(t, loc=t.loc)))
          types.push(t.value)
        }
      }
      Union({
        name,
        description,
        types,
        resolve_type: self.resolvers.type_resolvers.get(name),
      })
    }
    Enum => {
      let values : Array[EnumValueDef] = []
      for n in all {
        for v in n.values {
          let def = EnumValueDef::make(
            v.name.value,
            description?=description_of(v.description),
            value?=self.resolvers.enum_values.get(name + "." + v.name.value),
            deprecation_reason?=deprecation_reason(v.directives),
          )
          match values.search_by(x => x.name == def.name) {
            Some(i) => values[i] = def
            None => values.push(def)
          }
        }
      }
      Enum({ name, description, values, })
    }
    Scalar => {
      let url = specified_by_url(node.directives)
      match self.resolvers.scalars.get(name) {
        Some(s) =>
          Scalar({
            ..s,
            description: if description is Some(_) {
              description
            } else {
              s.description
            },
            specified_by_url: if url is Some(_) {
              url
            } else {
              s.specified_by_url
            },
          })
        None =>
          Scalar(ScalarType::make(name, description?, specified_by_url?=url))
      }
    }
    InputObject => {
      let fields : Array[InputValueDef] = []
      for n in all {
        for f in self.input_values(n.input_fields) {
          match fields.search_by(x => x.name == f.name) {
            Some(i) => fields[i] = f
            None => fields.push(f)
          }
        }
      }
      InputObject({
        name,
        description,
        fields,
        is_one_of: node.directives.iter().any(d => d.name.value == "oneOf"),
      })
    }
  }
}

///|
/// Set argument / input field defaults once the type map exists (they are
/// coerced against their types, as graphql-js `valueFromAST` does).
fn GraphQLSchema::with_defaults(
  self : GraphQLSchema,
  document : DocumentNode,
) -> GraphQLSchema {
  let defaults : Map[String, Map[String, ValueNode]] = Map([])
  let add = (owner : String, values : Array[InputValueDefinitionNode]) => {
    for v in values {
      if v.default_value is Some(dv) {
        match defaults.get(owner) {
          Some(m) => m[v.name.value] = dv
          None => defaults[owner] = Map([(v.name.value, dv)])
        }
      }
    }
  }
  for def in document.definitions {
    match def {
      Type(t) => {
        add(t.name.value, t.input_fields)
        for f in t.fields {
          add(t.name.value + "." + f.name.value, f.arguments)
        }
      }
      Directive(d) => add("@" + d.name.value, d.arguments)
      _ => ()
    }
  }
  if defaults.length() == 0 {
    return self
  }
  let apply = (owner : String, values : Array[InputValueDef]) => {
    match defaults.get(owner) {
      None => values
      Some(m) =>
        values.map(v => {
          match m.get(v.name) {
            Some(node) =>
              { ..v, default_value: self.value_from_ast(node, v.type_), }
            None => v
          }
        })
    }
  }
  let types : Map[String, NamedType] = Map([])
  for name, t in self.types {
    types[name] = match t {
      Object(o) =>
        Object({
          ..o,
          fields: o.fields.map(f => {
            ..f,
            args: apply(name + "." + f.name, f.args),
          }),
        })
      Interface(o) =>
        Interface({
          ..o,
          fields: o.fields.map(f => {
            ..f,
            args: apply(name + "." + f.name, f.args),
          }),
        })
      InputObject(io) => InputObject({ ..io, fields: apply(name, io.fields), })
      other => other
    }
  }
  {
    ..self,
    types,
    directives: self.directives.map(d => {
      ..d,
      args: apply("@" + d.name, d.args),
    }),
  }
}

///|
/// Build a schema from SDL (graphql-js `buildSchema`): parse, validate the
/// SDL, apply type extensions, then attach `resolvers`. Root types come from
/// the `schema` definition, or else the types named `Query`, `Mutation`
/// and `Subscription`. Unless `assume_valid`, the resulting schema is also
/// validated. Raises with every message (joined by blank lines).
pub fn GraphQLSchema::from_sdl(
  sdl : String,
  resolvers~ : Resolvers = Resolvers::new(),
  assume_valid~ : Bool = false,
  parse_options? : ParseOptions,
) -> GraphQLSchema raise GraphQLException {
  let document = parse(sdl, options?=parse_options)
  GraphQLSchema::from_document(document, resolvers~, assume_valid~)
}

///|
/// Build a schema from a parsed SDL document; see `from_sdl`.
pub fn GraphQLSchema::from_document(
  document : DocumentNode,
  resolvers~ : Resolvers = Resolvers::new(),
  assume_valid~ : Bool = false,
) -> GraphQLSchema raise GraphQLException {
  if !assume_valid {
    let errors = validate_sdl(document)
    if errors.length() > 0 {
      raise gql_error(errors.map(e => e.message).join("\n\n"))
    }
  }
  let type_defs : Array[TypeDefinitionNode] = []
  let extensions : Map[String, Array[TypeDefinitionNode]] = Map([])
  let directive_defs : Array[DirectiveDefinitionNode] = []
  let mut schema_def : SchemaDefinitionNode? = None
  let schema_extensions : Array[SchemaDefinitionNode] = []
  for def in document.definitions {
    match def {
      Schema(s) =>
        if s.extension {
          schema_extensions.push(s)
        } else {
          schema_def = Some(s)
        }
      Type(t) =>
        if t.extension {
          match extensions.get(t.name.value) {
            Some(xs) => xs.push(t)
            None => extensions[t.name.value] = [t]
          }
        } else {
          type_defs.push(t)
        }
      Directive(d) => directive_defs.push(d)
      _ => ()
    }
  }
  let known : Map[String, Bool] = Map([])
  for t in type_defs {
    known[t.name.value] = true
  }
  let builder : SdlBuilder = { type_defs: known, resolvers, }
  let std : Map[String, NamedType] = Map([])
  for s in specified_scalar_types() {
    std[s.name] = Scalar(s)
  }
  for t in introspection_types() {
    std[t.name()] = t
  }
  let order = OrderedNames::new()
  let type_map : Map[String, NamedType] = Map([])
  for t in type_defs {
    let name = t.name.value
    order.remove(name)
    order.add(name)
    type_map[name] = match std.get(name) {
      Some(s) => s
      None => builder.build_type(t, extensions.get(name).unwrap_or([]))
    }
  }
  let mut query : String? = None
  let mut mutation : String? = None
  let mut subscription : String? = None
  let op_nodes = match schema_def {
    Some(s) => [s] + schema_extensions
    None => schema_extensions
  }
  for s in op_nodes {
    for ot in s.operation_types {
      ignore(builder.type_ref(Named(ot.type_, loc=ot.type_.loc)))
      match ot.operation {
        Query => query = Some(ot.type_.value)
        Mutation => mutation = Some(ot.type_.value)
        Subscription => subscription = Some(ot.type_.value)
      }
    }
  }
  if schema_def is None {
    for name in order.order {
      match name {
        "Query" => query = Some(name)
        "Mutation" => mutation = Some(name)
        "Subscription" => subscription = Some(name)
        _ => ()
      }
    }
  }
  let directives : Array[DirectiveDef] = []
  for d in directive_defs {
    directives.push({
      name: d.name.value,
      description: description_of(d.description),
      locations: d.locations.map(l => l.value),
      args: builder.input_values(d.arguments),
      is_repeatable: d.repeatable,
      deprecation_reason: None,
    })
  }
  for s in specified_directives() {
    if !directives.iter().any(d => d.name == s.name) {
      directives.push(s)
    }
  }
  let schema = GraphQLSchema::assemble(
    query,
    mutation,
    subscription,
    order.order.map(n => type_map[n]),
    directives,
    schema_def.bind(s => description_of(s.description)),
  ).with_defaults(document)
  if !assume_valid {
    schema.assert_valid()
  }
  schema
}

///|
fn is_printable_as_block_string(value : String) -> Bool {
  if value == "" {
    return true
  }
  let mut is_empty_line = true
  let mut has_indent = false
  let mut has_common_indent = true
  let mut seen_non_empty_line = false
  for i in 0..<value.length() {
    let c = code_unit(value, i)
    match c {
      0x00
      | 0x01
      | 0x02
      | 0x03
      | 0x04
      | 0x05
      | 0x06
      | 0x07
      | 0x08
      | 0x0B
      | 0x0C
      | 0x0E
      | 0x0F => return false
      0x0D => return false
      0x0A => {
        if is_empty_line && !seen_non_empty_line {
          return false
        }
        seen_non_empty_line = true
        is_empty_line = true
        has_indent = false
      }
      0x09 | 0x20 => has_indent = has_indent || is_empty_line
      _ => {
        has_common_indent = has_common_indent && has_indent
        is_empty_line = false
      }
    }
  }
  if is_empty_line {
    return false
  }
  if has_common_indent && seen_non_empty_line {
    return false
  }
  true
}

///|
fn print_description(
  description : String?,
  indentation~ : String = "",
  first_in_block~ : Bool = true,
) -> String {
  guard description is Some(d) else { return "" }
  let block = if is_printable_as_block_string(d) {
    print_block_string(d)
  } else {
    print_string(d)
  }
  let prefix = if indentation != "" && !first_in_block {
    "\n" + indentation
  } else {
    indentation
  }
  prefix + block.replace_all(old="\n", new="\n" + indentation) + "\n"
}

///|
fn print_deprecated(reason : String?) -> String {
  match reason {
    None => ""
    Some(r) if r != default_deprecation_reason =>
      " @deprecated(reason: \{print_string(r)})"
    Some(_) => " @deprecated"
  }
}

///|
fn GraphQLSchema::print_input_value(
  self : GraphQLSchema,
  v : InputValueDef,
) -> String {
  let mut decl = v.name + ": " + v.type_.to_string()
  if v.default_value is Some(d) {
    let ast = self.ast_from_value(d, v.type_) catch { _ => None }
    if ast is Some(node) {
      decl = decl + " = " + print_value(node)
    }
  }
  decl + print_deprecated(v.deprecation_reason)
}

///|
fn GraphQLSchema::print_args(
  self : GraphQLSchema,
  args : Array[InputValueDef],
  indentation~ : String = "",
) -> String {
  if args.length() == 0 {
    return ""
  }
  if args.iter().all(a => a.description is (None | Some(""))) {
    return "(" + args.map(a => self.print_input_value(a)).join(", ") + ")"
  }
  let lines = args.mapi((i, a) => {
    print_description(
      a.description,
      indentation="  " + indentation,
      first_in_block=i == 0,
    ) +
    "  " +
    indentation +
    self.print_input_value(a)
  })
  "(\n" + lines.join("\n") + "\n" + indentation + ")"
}

///|
fn print_block(items : Array[String]) -> String {
  if items.length() != 0 {
    " {\n" + items.join("\n") + "\n}"
  } else {
    ""
  }
}

///|
fn GraphQLSchema::print_fields(
  self : GraphQLSchema,
  fields : Array[FieldDef],
) -> String {
  print_block(
    fields.mapi((i, f) => {
      print_description(f.description, indentation="  ", first_in_block=i == 0) +
      "  " +
      f.name +
      self.print_args(f.args, indentation="  ") +
      ": " +
      f.type_.to_string() +
      print_deprecated(f.deprecation_reason)
    }),
  )
}

///|
fn print_interfaces(interfaces : Array[String]) -> String {
  if interfaces.length() > 0 {
    " implements " + interfaces.join(" & ")
  } else {
    ""
  }
}

///|
/// The SDL of one named type (graphql-js `printType`).
pub fn GraphQLSchema::print_type(self : GraphQLSchema, t : NamedType) -> String {
  match t {
    Scalar(s) =>
      print_description(s.description) +
      "scalar \{s.name}" +
      (match s.specified_by_url {
        Some(u) => " @specifiedBy(url: \{print_string(u)})"
        None => ""
      })
    Object(o) =>
      print_description(o.description) +
      "type \{o.name}" +
      print_interfaces(o.interfaces) +
      self.print_fields(o.fields)
    Interface(o) =>
      print_description(o.description) +
      "interface \{o.name}" +
      print_interfaces(o.interfaces) +
      self.print_fields(o.fields)
    Union(u) =>
      print_description(u.description) +
      "union " +
      u.name +
      (if u.types.length() > 0 { " = " + u.types.join(" | ") } else { "" })
    Enum(e) =>
      print_description(e.description) +
      "enum \{e.name}" +
      print_block(
        e.values.mapi((i, v) => {
          print_description(
            v.description,
            indentation="  ",
            first_in_block=i == 0,
          ) +
          "  " +
          v.name +
          print_deprecated(v.deprecation_reason)
        }),
      )
    InputObject(io) =>
      print_description(io.description) +
      "input \{io.name}" +
      (if io.is_one_of { " @oneOf" } else { "" }) +
      print_block(
        io.fields.mapi((i, f) => {
          print_description(
            f.description,
            indentation="  ",
            first_in_block=i == 0,
          ) +
          "  " +
          self.print_input_value(f)
        }),
      )
  }
}

///|
fn GraphQLSchema::print_directive(
  self : GraphQLSchema,
  d : DirectiveDef,
) -> String {
  print_description(d.description) +
  "directive @" +
  d.name +
  self.print_args(d.args) +
  print_deprecated(d.deprecation_reason) +
  (if d.is_repeatable { " repeatable" } else { "" }) +
  " on " +
  d.locations.join(" | ")
}

///|
/// The schema as SDL (graphql-js `printSchema`): the schema definition when
/// root names are not the defaults, user directives, then user types in type
/// map order.
pub fn GraphQLSchema::print_schema(self : GraphQLSchema) -> String {
  let parts = []
  let common = self.query_type is (None | Some("Query")) &&
    self.mutation_type is (None | Some("Mutation")) &&
    self.subscription_type is (None | Some("Subscription"))
  if self.description is Some(_) || !common {
    let ops = []
    if self.query_type is Some(q) {
      ops.push("  query: \{q}")
    }
    if self.mutation_type is Some(m) {
      ops.push("  mutation: \{m}")
    }
    if self.subscription_type is Some(s) {
      ops.push("  subscription: \{s}")
    }
    parts.push(
      print_description(self.description) +
      "schema {\n" +
      ops.join("\n") +
      "\n}",
    )
  }
  for d in self.directives {
    if !is_specified_directive(d.name) {
      parts.push(self.print_directive(d))
    }
  }
  for name, t in self.types {
    if !is_specified_scalar(name) && !is_introspection_type(name) {
      parts.push(self.print_type(t))
    }
  }
  parts.join("\n\n")
}
