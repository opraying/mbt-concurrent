/// - **Overlay**: c-procedural — Document validation: a single-pass parallel visitor with graphql-js `TypeInfo`, running the specified executable rules (and the SDL rules used by `build_schema`) with graphql-js messages, locations and error order.

///|
/// A node visited during validation.
priv enum VNode {
  Document(DocumentNode)
  Operation(OperationDefinitionNode)
  VariableDefinition(VariableDefinitionNode)
  SelectionSet(SelectionSetNode)
  Field(FieldNode)
  Argument(ArgumentNode)
  FragmentSpread(FragmentSpreadNode)
  InlineFragment(InlineFragmentNode)
  FragmentDefinition(FragmentDefinitionNode)
  Value(ValueNode)
  ObjectField(ObjectFieldNode)
  Directive(DirectiveNode)
  NamedType(NameNode)
  WrapperType(TypeNode)
  SchemaDefinition(SchemaDefinitionNode)
  OperationTypeDefinition(OperationTypeDefinitionNode)
  TypeDefinition(TypeDefinitionNode)
  FieldDefinition(FieldDefinitionNode)
  InputValueDefinition(InputValueDefinitionNode)
  EnumValueDefinition(EnumValueDefinitionNode)
  DirectiveDefinition(DirectiveDefinitionNode)
}

///|
fn type_vnode(t : TypeNode) -> VNode {
  match t {
    Named(n, ..) => NamedType(n)
    _ => WrapperType(t)
  }
}

///|
fn directive_vnodes(ds : Array[DirectiveNode]) -> Array[VNode] {
  ds.map(d => Directive(d))
}

///|
/// Children in graphql-js `QueryDocumentKeys` order (descriptions and
/// names are not visited).
fn VNode::children(self : VNode) -> Array[VNode] {
  match self {
    Document(d) =>
      d.definitions.map(def => {
        match def {
          Operation(o) => Operation(o)
          Fragment(f) => FragmentDefinition(f)
          Schema(s) => SchemaDefinition(s)
          Type(t) => TypeDefinition(t)
          Directive(dd) => DirectiveDefinition(dd)
        }
      })
    Operation(o) => {
      let out : Array[VNode] = o.variable_definitions.map(v => {
        VariableDefinition(v)
      })
      out.append(directive_vnodes(o.directives))
      out.push(SelectionSet(o.selection_set))
      out
    }
    VariableDefinition(v) => {
      let out : Array[VNode] = [
        Value(Variable(v.variable, loc=v.variable_loc)),
        type_vnode(v.type_),
      ]
      if v.default_value is Some(dv) {
        out.push(Value(dv))
      }
      out.append(directive_vnodes(v.directives))
      out
    }
    SelectionSet(s) =>
      s.selections.map(sel => {
        match sel {
          Field(f) => Field(f)
          FragmentSpread(f) => FragmentSpread(f)
          InlineFragment(f) => InlineFragment(f)
        }
      })
    Field(f) => {
      let out : Array[VNode] = f.arguments.map(a => Argument(a))
      out.append(directive_vnodes(f.directives))
      if f.selection_set is Some(s) {
        out.push(SelectionSet(s))
      }
      out
    }
    Argument(a) => [Value(a.value)]
    FragmentSpread(f) => directive_vnodes(f.directives)
    InlineFragment(f) => {
      let out : Array[VNode] = []
      if f.type_condition is Some(t) {
        out.push(NamedType(t))
      }
      out.append(directive_vnodes(f.directives))
      out.push(SelectionSet(f.selection_set))
      out
    }
    FragmentDefinition(f) => {
      let out : Array[VNode] = [NamedType(f.type_condition)]
      out.append(directive_vnodes(f.directives))
      out.push(SelectionSet(f.selection_set))
      out
    }
    Value(List(vs, ..)) => vs.map(v => Value(v))
    Value(Object(fs, ..)) => fs.map(f => ObjectField(f))
    Value(_) => []
    ObjectField(f) => [Value(f.value)]
    Directive(d) => d.arguments.map(a => Argument(a))
    NamedType(_) => []
    WrapperType(List(t, ..) | NonNull(t, ..)) => [type_vnode(t)]
    WrapperType(Named(n, ..)) => [NamedType(n)]
    SchemaDefinition(s) => {
      let out = directive_vnodes(s.directives)
      out.append(s.operation_types.map(o => OperationTypeDefinition(o)))
      out
    }
    OperationTypeDefinition(o) => [NamedType(o.type_)]
    TypeDefinition(t) => {
      let out : Array[VNode] = t.interfaces.map(i => NamedType(i))
      out.append(directive_vnodes(t.directives))
      out.append(t.fields.map(f => FieldDefinition(f)))
      out.append(t.types.map(n => NamedType(n)))
      out.append(t.values.map(v => EnumValueDefinition(v)))
      out.append(t.input_fields.map(f => InputValueDefinition(f)))
      out
    }
    FieldDefinition(f) => {
      let out : Array[VNode] = f.arguments.map(a => InputValueDefinition(a))
      out.push(type_vnode(f.type_))
      out.append(directive_vnodes(f.directives))
      out
    }
    InputValueDefinition(v) => {
      let out : Array[VNode] = [type_vnode(v.type_)]
      if v.default_value is Some(dv) {
        out.push(Value(dv))
      }
      out.append(directive_vnodes(v.directives))
      out
    }
    EnumValueDefinition(v) => directive_vnodes(v.directives)
    DirectiveDefinition(d) => d.arguments.map(a => InputValueDefinition(a))
  }
}

///|
/// graphql-js `TypeInfo`.
priv struct TypeInfo {
  schema : GraphQLSchema
  type_stack : Array[TypeRef?]
  parent_type_stack : Array[String?]
  input_type_stack : Array[TypeRef?]
  field_def_stack : Array[FieldDef?]
  default_value_stack : Array[Json?]
  mut directive : DirectiveDef?
  mut argument : InputValueDef?
}

///|
fn TypeInfo::new(schema : GraphQLSchema) -> TypeInfo {
  {
    schema,
    type_stack: [],
    parent_type_stack: [],
    input_type_stack: [],
    field_def_stack: [],
    default_value_stack: [],
    directive: None,
    argument: None,
  }
}

///|
fn[T] top(xs : Array[T?]) -> T? {
  match xs.last() {
    Some(x) => x
    None => None
  }
}

///|
/// The type an AST type denotes, if its named type exists (graphql-js
/// `typeFromAST`).
fn GraphQLSchema::type_from_ast(self : GraphQLSchema, t : TypeNode) -> TypeRef? {
  if self.types.contains(t.named().value) {
    Some(TypeRef::from_ast(t))
  } else {
    None
  }
}

///|
fn TypeInfo::output(self : TypeInfo, t : TypeRef?) -> TypeRef? {
  match t {
    Some(r) if self.schema.is_output_ref(r) => Some(r)
    _ => None
  }
}

///|
fn TypeInfo::input(self : TypeInfo, t : TypeRef?) -> TypeRef? {
  match t {
    Some(r) if self.schema.is_input_ref(r) => Some(r)
    _ => None
  }
}

///|
fn TypeInfo::enter(self : TypeInfo, node : VNode) -> Unit {
  let schema = self.schema
  match node {
    SelectionSet(_) => {
      let named = match top(self.type_stack) {
        Some(t) =>
          match schema.types.get(t.name()) {
            Some(n) if n.is_composite() => Some(n.name())
            _ => None
          }
        None => None
      }
      self.parent_type_stack.push(named)
    }
    Field(f) => {
      let def = match top(self.parent_type_stack) {
        Some(p) => schema.field_def(p, f.name.value)
        None => None
      }
      self.field_def_stack.push(def)
      self.type_stack.push(self.output(def.map(d => d.type_)))
    }
    Directive(d) => self.directive = schema.get_directive(d.name.value)
    Operation(o) => {
      let root = match schema.root_type(o.operation) {
        Some(r) if schema.types.get(r) is Some(Object(_)) =>
          Some(TypeRef::named(r))
        _ => None
      }
      self.type_stack.push(root)
    }
    InlineFragment(f) => {
      let t = match f.type_condition {
        Some(c) =>
          if schema.types.contains(c.value) {
            Some(TypeRef::named(c.value))
          } else {
            None
          }
        None => top(self.type_stack).map(t => TypeRef::named(t.name()))
      }
      self.type_stack.push(self.output(t))
    }
    FragmentDefinition(f) => {
      let t = if schema.types.contains(f.type_condition.value) {
        Some(TypeRef::named(f.type_condition.value))
      } else {
        None
      }
      self.type_stack.push(self.output(t))
    }
    VariableDefinition(v) =>
      self.input_type_stack.push(self.input(schema.type_from_ast(v.type_)))
    Argument(a) => {
      let args = match self.directive {
        Some(d) => Some(d.args)
        None =>
          match top(self.field_def_stack) {
            Some(f) => Some(f.args)
            None => None
          }
      }
      let def = match args {
        Some(args) => args.iter().find_first(x => x.name == a.name.value)
        None => None
      }
      self.argument = def
      self.default_value_stack.push(
        match def {
          Some(d) => d.default_value
          None => None
        },
      )
      self.input_type_stack.push(self.input(def.map(d => d.type_)))
    }
    Value(List(_, ..)) => {
      let item = match top(self.input_type_stack) {
        Some(t) =>
          match t.nullable() {
            List(i) => Some(i)
            other => Some(other)
          }
        None => None
      }
      self.default_value_stack.push(None)
      self.input_type_stack.push(self.input(item))
    }
    ObjectField(f) => {
      let field = match top(self.input_type_stack) {
        Some(t) =>
          match schema.types.get(t.name()) {
            Some(InputObject(io)) =>
              io.fields.iter().find_first(x => x.name == f.name.value)
            _ => None
          }
        None => None
      }
      self.default_value_stack.push(
        match field {
          Some(x) => x.default_value
          None => None
        },
      )
      self.input_type_stack.push(self.input(field.map(x => x.type_)))
    }
    _ => ()
  }
}

///|
fn TypeInfo::leave(self : TypeInfo, node : VNode) -> Unit {
  match node {
    SelectionSet(_) => self.parent_type_stack.pop() |> ignore
    Field(_) => {
      self.field_def_stack.pop() |> ignore
      self.type_stack.pop() |> ignore
    }
    Directive(_) => self.directive = None
    Operation(_) | InlineFragment(_) | FragmentDefinition(_) =>
      self.type_stack.pop() |> ignore
    VariableDefinition(_) => self.input_type_stack.pop() |> ignore
    Argument(_) => {
      self.argument = None
      self.default_value_stack.pop() |> ignore
      self.input_type_stack.pop() |> ignore
    }
    Value(List(_, ..)) | ObjectField(_) => {
      self.default_value_stack.pop() |> ignore
      self.input_type_stack.pop() |> ignore
    }
    _ => ()
  }
}

///|
/// Visit `node` depth-first; `enter` returns false to skip the subtree
/// (then `leave` is not called for the node).
fn walk(
  ti : TypeInfo?,
  node : VNode,
  ancestors : Array[VNode],
  enter : (VNode, Array[VNode]) -> Bool,
  leave : (VNode, Array[VNode]) -> Unit,
) -> Unit {
  if ti is Some(t) {
    t.enter(node)
  }
  if !enter(node, ancestors) {
    if ti is Some(t) {
      t.leave(node)
    }
    return
  }
  ancestors.push(node)
  for child in node.children() {
    walk(ti, child, ancestors, enter, leave)
  }
  ancestors.pop() |> ignore
  leave(node, ancestors)
  if ti is Some(t) {
    t.leave(node)
  }
}

///|
priv struct VariableUsage {
  name : String
  loc : Location
  type_ : TypeRef?
  default_value : Json?
  parent_type : TypeRef?
}

///|
priv struct Ctx {
  schema : GraphQLSchema?
  doc : DocumentNode
  errors : Array[GraphQLError]
  max_errors : Int32
  mut aborted : Bool
  hide_suggestions : Bool
  ti : TypeInfo?
  fragments : Map[String, FragmentDefinitionNode]
  spreads_cache : Map[Int32, Array[FragmentSpreadNode]]
  usages_cache : Map[Int32, Array[VariableUsage]]
  ancestors : Array[VNode]
}

///|
fn Ctx::new(
  schema : GraphQLSchema?,
  doc : DocumentNode,
  max_errors : Int32,
  hide_suggestions : Bool,
) -> Ctx {
  let fragments : Map[String, FragmentDefinitionNode] = Map([])
  for d in doc.definitions {
    if d is Fragment(f) && !fragments.contains(f.name.value) {
      fragments[f.name.value] = f
    }
  }
  {
    schema,
    doc,
    errors: [],
    max_errors,
    aborted: false,
    hide_suggestions,
    ti: schema.map(TypeInfo::new),
    fragments,
    spreads_cache: Map([]),
    usages_cache: Map([]),
    ancestors: [],
  }
}

///|
fn Ctx::report(self : Ctx, message : String, locs : Array[Location]) -> Unit {
  if self.aborted {
    return
  }
  if self.errors.length() >= self.max_errors {
    self.errors.push(
      GraphQLError::make(
        "Too many validation errors, error limit reached. Validation aborted.",
      ),
    )
    self.aborted = true
    return
  }
  self.errors.push(
    GraphQLError::make(
      message,
      locations=locs.map(l => SourceLocation::of(self.doc.source, l.start)),
    ),
  )
}

///|
fn Ctx::sch(self : Ctx) -> GraphQLSchema {
  match self.ti {
    Some(t) => t.schema
    None => panic()
  }
}

///|
fn Ctx::get_type(self : Ctx) -> TypeRef? {
  top(self.ti.unwrap().type_stack)
}

///|
fn Ctx::parent_type(self : Ctx) -> String? {
  top(self.ti.unwrap().parent_type_stack)
}

///|
fn Ctx::input_type(self : Ctx) -> TypeRef? {
  top(self.ti.unwrap().input_type_stack)
}

///|
fn Ctx::parent_input_type(self : Ctx) -> TypeRef? {
  let s = self.ti.unwrap().input_type_stack
  if s.length() > 1 {
    s[s.length() - 2]
  } else {
    None
  }
}

///|
fn Ctx::field_def(self : Ctx) -> FieldDef? {
  top(self.ti.unwrap().field_def_stack)
}

///|
/// graphql-js `getFragmentSpreads` (stack order).
fn Ctx::fragment_spreads(
  self : Ctx,
  set : SelectionSetNode,
) -> Array[FragmentSpreadNode] {
  if self.spreads_cache.get(set.loc.start) is Some(s) {
    return s
  }
  let spreads = []
  let to_visit = [set]
  while to_visit.pop() is Some(s) {
    for sel in s.selections {
      match sel {
        FragmentSpread(f) => spreads.push(f)
        Field({ selection_set: Some(ss), .. }) => to_visit.push(ss)
        InlineFragment(f) => to_visit.push(f.selection_set)
        _ => ()
      }
    }
  }
  self.spreads_cache[set.loc.start] = spreads
  spreads
}

///|
fn Ctx::referenced_fragments(
  self : Ctx,
  sets : Array[SelectionSetNode],
) -> Array[FragmentDefinitionNode] {
  let names = OrderedNames::new()
  for s in sets {
    for sp in self.fragment_spreads(s) {
      names.add(sp.name.value)
    }
  }
  let out = []
  let mut i = 0
  while i < names.order.length() {
    let name = names.order[i]
    i += 1
    if self.fragments.get(name) is Some(f) {
      out.push(f)
      for sp in self.fragment_spreads(f.selection_set) {
        names.add(sp.name.value)
      }
    }
  }
  out
}

///|
fn Ctx::variable_usages_of(
  self : Ctx,
  key : Int32,
  node : VNode,
) -> Array[VariableUsage] {
  if self.usages_cache.get(key) is Some(u) {
    return u
  }
  let ti = TypeInfo::new(self.sch())
  let usages = []
  walk(
    Some(ti),
    node,
    [],
    (n, _) => {
      match n {
        VariableDefinition(_) => false
        Value(Variable(name, loc~)) => {
          let s = ti.input_type_stack
          usages.push({
            name: name.value,
            loc,
            type_: top(s),
            default_value: top(ti.default_value_stack),
            parent_type: if s.length() > 1 {
              s[s.length() - 2]
            } else {
              None
            },
          })
          true
        }
        _ => true
      }
    },
    (_, _) => (),
  )
  self.usages_cache[key] = usages
  usages
}

///|
fn Ctx::recursive_variable_usages(
  self : Ctx,
  op : OperationDefinitionNode,
) -> Array[VariableUsage] {
  let out = self.variable_usages_of(op.loc.start, Operation(op)).copy()
  for f in self.referenced_fragments([op.selection_set]) {
    out.append(self.variable_usages_of(f.loc.start, FragmentDefinition(f)))
  }
  out
}

///|
priv struct Rule {
  enter : (VNode) -> Bool
  leave : (VNode) -> Unit
}

///|
fn rule(enter? : (VNode) -> Bool, leave? : (VNode) -> Unit) -> Rule {
  { enter: enter.unwrap_or(_ => true), leave: leave.unwrap_or(_ => ()), }
}

///|
/// Run rules in parallel over the document (graphql-js `visitInParallel`).
fn Ctx::run(self : Ctx, rules : Array[Rule]) -> Unit {
  let skipping : Array[Int32?] = Array::make(rules.length(), None)
  walk(
    self.ti,
    Document(self.doc),
    self.ancestors,
    (node, ancestors) => {
      if self.aborted {
        return false
      }
      let depth = ancestors.length()
      for i, r in rules {
        if skipping[i] is None && !(r.enter)(node) {
          skipping[i] = Some(depth)
        }
        if self.aborted {
          return false
        }
      }
      true
    },
    (node, ancestors) => {
      if self.aborted {
        return
      }
      let depth = ancestors.length()
      for i, r in rules {
        match skipping[i] {
          None => (r.leave)(node)
          Some(d) if d == depth => skipping[i] = None
          _ => ()
        }
        if self.aborted {
          return
        }
      }
    },
  )
}

// ---------------------------------------------------------------------------
// Executable rules.

///|
fn executable_definitions_rule(ctx : Ctx) -> Rule {
  rule(enter=n => {
    guard n is Document(d) else { return true }
    for def in d.definitions {
      let name = match def {
        Operation(_) | Fragment(_) => continue
        Schema(_) => "schema"
        Type(t) => "\"" + t.name.value + "\""
        Directive(dd) => "\"" + dd.name.value + "\""
      }
      ctx.report("The \{name} definition is not executable.", [def.loc()])
    }
    false
  })
}

///|
fn unique_operation_names_rule(ctx : Ctx) -> Rule {
  let known : Map[String, NameNode] = Map([])
  rule(enter=n => {
    match n {
      Operation(o) => {
        if o.name is Some(name) {
          match known.get(name.value) {
            Some(prev) =>
              ctx.report(
                "There can be only one operation named \"\{name.value}\".",
                [prev.loc, name.loc],
              )
            None => known[name.value] = name
          }
        }
        false
      }
      FragmentDefinition(_) => false
      _ => true
    }
  })
}

///|
fn lone_anonymous_operation_rule(ctx : Ctx) -> Rule {
  let count = [0]
  rule(enter=n => {
    match n {
      Document(d) =>
        count[0] = d.definitions.filter(x => x is Operation(_)).length()
      Operation(o) =>
        if o.name is None && count[0] > 1 {
          ctx.report(
            "This anonymous operation must be the only defined operation.",
            [o.loc],
          )
        }
      _ => ()
    }
    true
  })
}

///|
fn single_field_subscriptions_rule(ctx : Ctx) -> Rule {
  rule(enter=n => {
    guard n is Operation(o) && o.operation is Subscription else { return true }
    let schema = ctx.sch()
    guard schema.subscription_type is Some(sub) else { return true }
    let fields = schema.collect_fields(
      ctx.fragments,
      Map([]),
      sub,
      o.selection_set,
    )
    let op_name = o.name.map(x => x.value)
    if fields.length() > 1 {
      let extra = []
      for i in 1..<fields.length() {
        for f in fields[i].1 {
          extra.push(f.loc)
        }
      }
      ctx.report(
        match op_name {
          Some(name) =>
            "Subscription \"\{name}\" must select only one top level field."
          None => "Anonymous Subscription must select only one top level field."
        },
        extra,
      )
    }
    for entry in fields {
      if entry.1[0].name.value.has_prefix("__") {
        ctx.report(
          match op_name {
            Some(name) =>
              "Subscription \"\{name}\" must not select an introspection top level field."
            None =>
              "Anonymous Subscription must not select an introspection top level field."
          },
          entry.1.map(f => f.loc),
        )
      }
    }
    true
  })
}

///|
fn is_sdl_definition(d : DefinitionNode?) -> Bool {
  d is Some(Schema(_) | Type(_) | Directive(_))
}

///|
fn standard_type_names() -> Array[String] {
  let out = specified_scalar_types().map(s => s.name)
  out.append(introspection_types().map(t => t.name()))
  out
}

///|
fn known_type_names_rule(ctx : Ctx) -> Rule {
  let existing : Map[String, Bool] = Map([])
  if ctx.schema is Some(s) {
    for name, _ in s.types {
      existing[name] = true
    }
  }
  let defined : Map[String, Bool] = Map([])
  for d in ctx.doc.definitions {
    if d is Type(t) && !t.extension {
      defined[t.name.value] = true
    }
  }
  let type_names = []
  for k, _ in existing {
    type_names.push(k)
  }
  for k, _ in defined {
    type_names.push(k)
  }
  let standard = standard_type_names()
  rule(enter=n => {
    guard n is NamedType(name) else { return true }
    if existing.contains(name.value) || defined.contains(name.value) {
      return true
    }
    let top_def : DefinitionNode? = match ctx.ancestors.get(1) {
      Some(Operation(o)) => Some(Operation(o))
      Some(FragmentDefinition(f)) => Some(Fragment(f))
      Some(SchemaDefinition(s)) => Some(Schema(s))
      Some(TypeDefinition(t)) => Some(Type(t))
      Some(DirectiveDefinition(d)) => Some(Directive(d))
      _ => None
    }
    let is_sdl = is_sdl_definition(top_def)
    if is_sdl && standard.contains(name.value) {
      return true
    }
    let suggestions = if ctx.hide_suggestions {
      []
    } else {
      let options = if is_sdl { standard + type_names } else { type_names }
      suggestion_list(name.value, options)
    }
    ctx.report("Unknown type \"\{name.value}\"." + did_you_mean(suggestions), [
      name.loc,
    ])
    true
  })
}

///|
fn fragments_on_composite_types_rule(ctx : Ctx) -> Rule {
  rule(enter=n => {
    match n {
      InlineFragment({ type_condition: Some(tc), .. }) =>
        if ctx.sch().types.get(tc.value) is Some(t) && !t.is_composite() {
          ctx.report(
            "Fragment cannot condition on non composite type \"\{tc.value}\".",
            [tc.loc],
          )
        }
      FragmentDefinition(f) => {
        let tc = f.type_condition
        if ctx.sch().types.get(tc.value) is Some(t) && !t.is_composite() {
          ctx.report(
            "Fragment \"\{f.name.value}\" cannot condition on non composite type \"\{tc.value}\".",
            [tc.loc],
          )
        }
      }
      _ => ()
    }
    true
  })
}

///|
fn variables_are_input_types_rule(ctx : Ctx) -> Rule {
  rule(enter=n => {
    if n is VariableDefinition(v) &&
      ctx.sch().type_from_ast(v.type_) is Some(t) &&
      !ctx.sch().is_input_ref(t) {
      ctx.report(
        "Variable \"$\{v.variable.value}\" cannot be non-input type \"\{print_type(v.type_)}\".",
        [v.type_.loc()],
      )
    }
    true
  })
}

///|
fn scalar_leafs_rule(ctx : Ctx) -> Rule {
  rule(enter=n => {
    guard n is Field(f) && ctx.get_type() is Some(t) else { return true }
    let leaf = ctx.sch().types.get(t.name()) is Some(nt) && nt.is_leaf()
    let name = f.name.value
    if leaf {
      if f.selection_set is Some(ss) {
        ctx.report(
          "Field \"\{name}\" must not have a selection since type \"\{t}\" has no subfields.",
          [ss.loc],
        )
      }
    } else {
      match f.selection_set {
        None =>
          ctx.report(
            "Field \"\{name}\" of type \"\{t}\" must have a selection of subfields. Did you mean \"\{name} { ... }\"?",
            [f.loc],
          )
        Some(ss) if ss.selections.length() == 0 =>
          ctx.report(
            "Field \"\{name}\" of type \"\{t}\" must have at least one field selected.",
            [f.loc],
          )
        _ => ()
      }
    }
    true
  })
}

///|
fn suggested_type_names(
  schema : GraphQLSchema,
  parent : String,
  field : String,
) -> Array[String] {
  guard schema.types.get(parent) is Some(pt) && pt.is_abstract() else {
    return []
  }
  let suggested = OrderedNames::new()
  let usage : Map[String, Int32] = Map([])
  for possible in schema.possible_types(parent) {
    guard schema.types.get(possible) is Some(p) && p.field(field) is Some(_) else {
      continue
    }
    suggested.add(possible)
    usage[possible] = 1
    for iname in p.interfaces() {
      guard schema.types.get(iname) is Some(i) && i.field(field) is Some(_) else {
        continue
      }
      suggested.add(iname)
      usage[iname] = usage.get(iname).unwrap_or(0) + 1
    }
  }
  let names = suggested.order.copy()
  names.sort_by((a, b) => {
    let diff = usage.get(b).unwrap_or(0) - usage.get(a).unwrap_or(0)
    if diff != 0 {
      return diff
    }
    if schema.types.get(a) is Some(Interface(_)) && schema.is_sub_type(a, b) {
      return -1
    }
    if schema.types.get(b) is Some(Interface(_)) && schema.is_sub_type(b, a) {
      return 1
    }
    natural_compare(a, b)
  })
  names
}

///|
fn fields_on_correct_type_rule(ctx : Ctx) -> Rule {
  rule(enter=n => {
    guard n is Field(f) && ctx.parent_type() is Some(parent) else {
      return true
    }
    if ctx.field_def() is None {
      let schema = ctx.sch()
      let name = f.name.value
      let mut suggestion = did_you_mean(
        if ctx.hide_suggestions {
          []
        } else {
          suggested_type_names(schema, parent, name)
        },
        sub="to use an inline fragment on",
      )
      if suggestion == "" {
        suggestion = did_you_mean(
          if ctx.hide_suggestions {
            []
          } else {
            match schema.types.get(parent) {
              Some(Object(_) | Interface(_) as t) =>
                suggestion_list(name, t.fields().map(x => x.name))
              _ => []
            }
          },
        )
      }
      ctx.report(
        "Cannot query field \"\{name}\" on type \"\{parent}\"." + suggestion,
        [f.loc],
      )
    }
    true
  })
}

///|
fn unique_fragment_names_rule(ctx : Ctx) -> Rule {
  let known : Map[String, NameNode] = Map([])
  rule(enter=n => {
    match n {
      Operation(_) => false
      FragmentDefinition(f) => {
        match known.get(f.name.value) {
          Some(prev) =>
            ctx.report(
              "There can be only one fragment named \"\{f.name.value}\".",
              [prev.loc, f.name.loc],
            )
          None => known[f.name.value] = f.name
        }
        false
      }
      _ => true
    }
  })
}

///|
fn known_fragment_names_rule(ctx : Ctx) -> Rule {
  rule(enter=n => {
    if n is FragmentSpread(s) && !ctx.fragments.contains(s.name.value) {
      ctx.report("Unknown fragment \"\{s.name.value}\".", [s.name.loc])
    }
    true
  })
}

///|
fn no_unused_fragments_rule(ctx : Ctx) -> Rule {
  let ops : Array[SelectionSetNode] = []
  let frags : Array[FragmentDefinitionNode] = []
  rule(
    enter=n => {
      match n {
        Operation(o) => {
          ops.push(o.selection_set)
          false
        }
        FragmentDefinition(f) => {
          frags.push(f)
          false
        }
        _ => true
      }
    },
    leave=n => {
      guard n is Document(_) else { return }
      let used : Map[String, Bool] = Map([])
      for f in ctx.referenced_fragments(ops) {
        used[f.name.value] = true
      }
      for f in frags {
        if !used.contains(f.name.value) {
          ctx.report("Fragment \"\{f.name.value}\" is never used.", [f.loc])
        }
      }
    },
  )
}

///|
fn possible_fragment_spreads_rule(ctx : Ctx) -> Rule {
  rule(enter=n => {
    let schema = ctx.sch()
    let composite = (name : String) => {
      schema.types.get(name) is Some(t) && t.is_composite()
    }
    match n {
      InlineFragment(f) =>
        if ctx.get_type() is Some(ft) &&
          ctx.parent_type() is Some(pt) &&
          composite(ft.name()) &&
          composite(pt) &&
          !schema.do_types_overlap(ft.name(), pt) {
          ctx.report(
            "Fragment cannot be spread here as objects of type \"\{pt}\" can never be of type \"\{ft}\".",
            [f.loc],
          )
        }
      FragmentSpread(s) => {
        let frag_type = match ctx.fragments.get(s.name.value) {
          Some(fd) if composite(fd.type_condition.value) =>
            Some(fd.type_condition.value)
          _ => None
        }
        if frag_type is Some(ft) &&
          ctx.parent_type() is Some(pt) &&
          !schema.do_types_overlap(ft, pt) {
          ctx.report(
            "Fragment \"\{s.name.value}\" cannot be spread here as objects of type \"\{pt}\" can never be of type \"\{ft}\".",
            [s.loc],
          )
        }
      }
      _ => ()
    }
    true
  })
}

///|
fn no_fragment_cycles_rule(ctx : Ctx) -> Rule {
  let visited : Map[String, Bool] = Map([])
  let spread_path : Array[FragmentSpreadNode] = []
  let index_by_name : Map[String, Int32] = Map([])
  fn detect(fragment : FragmentDefinitionNode) -> Unit {
    let name = fragment.name.value
    if visited.contains(name) {
      return
    }
    visited[name] = true
    let spreads = ctx.fragment_spreads(fragment.selection_set)
    if spreads.length() == 0 {
      return
    }
    index_by_name[name] = spread_path.length()
    for spread in spreads {
      let spread_name = spread.name.value
      let cycle_index = index_by_name.get(spread_name)
      spread_path.push(spread)
      match cycle_index {
        None => if ctx.fragments.get(spread_name) is Some(f) { detect(f) }
        Some(ci) => {
          let cycle = spread_path[ci:].to_owned()
          let via = cycle[0:cycle.length() - 1]
            .to_owned()
            .map(s => "\"" + s.name.value + "\"")
            .join(", ")
          ctx.report(
            "Cannot spread fragment \"\{spread_name}\" within itself" +
            (if via != "" { " via \{via}." } else { "." }),
            cycle.map(s => s.loc),
          )
        }
      }
      spread_path.pop() |> ignore
    }
    index_by_name.remove(name)
  }

  rule(enter=n => {
    match n {
      Operation(_) => false
      FragmentDefinition(f) => {
        detect(f)
        false
      }
      _ => true
    }
  })
}

///|
fn[T] group_by(xs : Array[T], key : (T) -> String) -> Array[(String, Array[T])] {
  let order : Array[(String, Array[T])] = []
  let index : Map[String, Int32] = Map([])
  for x in xs {
    let k = key(x)
    match index.get(k) {
      Some(i) => order[i].1.push(x)
      None => {
        index[k] = order.length()
        order.push((k, [x]))
      }
    }
  }
  order
}

///|
fn unique_variable_names_rule(ctx : Ctx) -> Rule {
  rule(enter=n => {
    if n is Operation(o) {
      for g in group_by(o.variable_definitions, v => v.variable.value) {
        if g.1.length() > 1 {
          ctx.report(
            "There can be only one variable named \"$\{g.0}\".",
            g.1.map(v => v.variable.loc),
          )
        }
      }
    }
    true
  })
}

///|
fn no_undefined_variables_rule(ctx : Ctx) -> Rule {
  let defined : Map[String, Bool] = Map([])
  rule(
    enter=n => {
      match n {
        Operation(_) => defined.clear()
        VariableDefinition(v) => defined[v.variable.value] = true
        _ => ()
      }
      true
    },
    leave=n => {
      guard n is Operation(o) else { return }
      for u in ctx.recursive_variable_usages(o) {
        if !defined.contains(u.name) {
          ctx.report(
            match o.name {
              Some(name) =>
                "Variable \"$\{u.name}\" is not defined by operation \"\{name.value}\"."
              None => "Variable \"$\{u.name}\" is not defined."
            },
            [u.loc, o.loc],
          )
        }
      }
    },
  )
}

///|
fn no_unused_variables_rule(ctx : Ctx) -> Rule {
  let defs : Array[VariableDefinitionNode] = []
  rule(
    enter=n => {
      match n {
        Operation(_) => defs.clear()
        VariableDefinition(v) => defs.push(v)
        _ => ()
      }
      true
    },
    leave=n => {
      guard n is Operation(o) else { return }
      let used : Map[String, Bool] = Map([])
      for u in ctx.recursive_variable_usages(o) {
        used[u.name] = true
      }
      for v in defs {
        if !used.contains(v.variable.value) {
          ctx.report(
            match o.name {
              Some(name) =>
                "Variable \"$\{v.variable.value}\" is never used in operation \"\{name.value}\"."
              None => "Variable \"$\{v.variable.value}\" is never used."
            },
            [v.loc],
          )
        }
      }
    },
  )
}

///|
fn defined_directives(ctx : Ctx) -> Array[DirectiveDef] {
  match ctx.schema {
    Some(s) => s.directives
    None => specified_directives()
  }
}

///|
fn directive_location_for(ancestors : Array[VNode]) -> String? {
  guard ancestors.last() is Some(applied) else { return None }
  match applied {
    Operation(o) =>
      Some(
        match o.operation {
          Query => "QUERY"
          Mutation => "MUTATION"
          Subscription => "SUBSCRIPTION"
        },
      )
    Field(_) => Some("FIELD")
    FragmentSpread(_) => Some("FRAGMENT_SPREAD")
    InlineFragment(_) => Some("INLINE_FRAGMENT")
    FragmentDefinition(_) => Some("FRAGMENT_DEFINITION")
    VariableDefinition(_) => Some("VARIABLE_DEFINITION")
    SchemaDefinition(_) => Some("SCHEMA")
    TypeDefinition(t) =>
      Some(
        match t.kind {
          Scalar => "SCALAR"
          Object => "OBJECT"
          Interface => "INTERFACE"
          Union => "UNION"
          Enum => "ENUM"
          InputObject => "INPUT_OBJECT"
        },
      )
    FieldDefinition(_) => Some("FIELD_DEFINITION")
    EnumValueDefinition(_) => Some("ENUM_VALUE")
    InputValueDefinition(_) =>
      match ancestors.get(ancestors.length() - 2) {
        Some(TypeDefinition({ kind: InputObject, extension: false, .. })) =>
          Some("INPUT_FIELD_DEFINITION")
        _ => Some("ARGUMENT_DEFINITION")
      }
    DirectiveDefinition(_) => Some("DIRECTIVE_DEFINITION")
    _ => None
  }
}

///|
fn known_directives_rule(ctx : Ctx) -> Rule {
  let locations : Map[String, Array[String]] = Map([])
  for d in defined_directives(ctx) {
    locations[d.name] = d.locations
  }
  for def in ctx.doc.definitions {
    if def is Directive(d) {
      locations[d.name.value] = d.locations.map(l => l.value)
    }
  }
  rule(enter=n => {
    guard n is Directive(d) else { return true }
    let name = d.name.value
    guard locations.get(name) is Some(locs) else {
      ctx.report("Unknown directive \"@\{name}\".", [d.loc])
      return true
    }
    if directive_location_for(ctx.ancestors) is Some(candidate) &&
      !locs.contains(candidate) {
      ctx.report("Directive \"@\{name}\" may not be used on \{candidate}.", [
        d.loc,
      ])
    }
    true
  })
}

///|
fn unique_directives_per_location_rule(ctx : Ctx) -> Rule {
  let unique : Map[String, Bool] = Map([])
  for d in defined_directives(ctx) {
    unique[d.name] = !d.is_repeatable
  }
  for def in ctx.doc.definitions {
    if def is Directive(d) {
      unique[d.name.value] = !d.repeatable
    }
  }
  let schema_directives : Map[String, DirectiveNode] = Map([])
  let type_directives : Map[String, Map[String, DirectiveNode]] = Map([])
  rule(enter=n => {
    let (directives, seen) : (Array[DirectiveNode], Map[String, DirectiveNode]) = match
      n {
      SchemaDefinition(s) => (s.directives, schema_directives)
      TypeDefinition(t) => {
        let seen = match type_directives.get(t.name.value) {
          Some(m) => m
          None => {
            let m = Map([])
            type_directives[t.name.value] = m
            m
          }
        }
        (t.directives, seen)
      }
      Operation(o) => (o.directives, Map([]))
      VariableDefinition(v) => (v.directives, Map([]))
      Field(f) => (f.directives, Map([]))
      FragmentSpread(f) => (f.directives, Map([]))
      InlineFragment(f) => (f.directives, Map([]))
      FragmentDefinition(f) => (f.directives, Map([]))
      FieldDefinition(f) => (f.directives, Map([]))
      InputValueDefinition(f) => (f.directives, Map([]))
      EnumValueDefinition(f) => (f.directives, Map([]))
      _ => return true
    }
    for d in directives {
      let name = d.name.value
      if unique.get(name) is Some(true) {
        match seen.get(name) {
          Some(prev) =>
            ctx.report(
              "The directive \"@\{name}\" can only be used once at this location.",
              [prev.loc, d.loc],
            )
          None => seen[name] = d
        }
      }
    }
    true
  })
}

///|
fn known_argument_names_on_directives_rule(ctx : Ctx) -> Rule {
  let directive_args : Map[String, Array[String]] = Map([])
  for d in defined_directives(ctx) {
    directive_args[d.name] = d.args.map(a => a.name)
  }
  for def in ctx.doc.definitions {
    if def is Directive(d) {
      let names = OrderedNames::new()
      for a in d.arguments {
        names.add(a.name.value)
      }
      directive_args[d.name.value] = names.order
    }
  }
  rule(enter=n => {
    match n {
      Directive(d) => {
        let name = d.name.value
        if directive_args.get(name) is Some(known) {
          for a in d.arguments {
            if !known.contains(a.name.value) {
              let suggestions = if ctx.hide_suggestions {
                []
              } else {
                suggestion_list(a.name.value, known)
              }
              ctx.report(
                "Unknown argument \"\{a.name.value}\" on directive \"@\{name}\"." +
                (if ctx.hide_suggestions {
                  ""
                } else {
                  did_you_mean(suggestions)
                }),
                [a.loc],
              )
            }
          }
        }
        false
      }
      _ => true
    }
  })
}

///|
fn known_argument_names_rule(ctx : Ctx) -> Rule {
  let on_directives = known_argument_names_on_directives_rule(ctx)
  rule(enter=n => {
    match n {
      Directive(_) => (on_directives.enter)(n)
      Argument(a) => {
        if ctx.ti.unwrap().argument is None &&
          ctx.field_def() is Some(fd) &&
          ctx.parent_type() is Some(pt) {
          let suggestions = if ctx.hide_suggestions {
            []
          } else {
            suggestion_list(a.name.value, fd.args.map(x => x.name))
          }
          ctx.report(
            "Unknown argument \"\{a.name.value}\" on field \"\{pt}.\{fd.name}\"." +
            did_you_mean(suggestions),
            [a.loc],
          )
        }
        true
      }
      _ => true
    }
  })
}

///|
fn unique_argument_names_rule(ctx : Ctx) -> Rule {
  let check = (args : Array[ArgumentNode]) => {
    for g in group_by(args, a => a.name.value) {
      if g.1.length() > 1 {
        ctx.report(
          "There can be only one argument named \"\{g.0}\".",
          g.1.map(a => a.name.loc),
        )
      }
    }
  }
  rule(enter=n => {
    match n {
      Field(f) => check(f.arguments)
      Directive(d) => check(d.arguments)
      _ => ()
    }
    true
  })
}

///|
fn is_valid_value_node(ctx : Ctx, node : ValueNode) -> Unit {
  guard ctx.input_type() is Some(location_type) else { return }
  let schema = ctx.sch()
  guard schema.types.get(location_type.name()) is Some(t) else { return }
  if !t.is_leaf() {
    ctx.report(
      "Expected value of type \"\{location_type}\", found \{print_value(node)}.",
      [node.loc()],
    )
    return
  }
  try
    schema.leaf_parse_literal(
      t,
      node,
      None,
      hide_suggestions=ctx.hide_suggestions,
    )
  catch {
    GraphQLException(e) => ctx.report(e.message, [node.loc()])
    err =>
      ctx.report(
        "Expected value of type \"\{location_type}\", found \{print_value(node)}; " +
        error_message(err),
        [node.loc()],
      )
  } noraise {
    _ => ()
  }
}

///|
fn values_of_correct_type_rule(ctx : Ctx) -> Rule {
  rule(enter=n => {
    match n {
      Value(List(_, ..) as node) => {
        let is_list = ctx.parent_input_type() is Some(t) &&
          t.nullable() is List(_)
        if !is_list {
          is_valid_value_node(ctx, node)
          return false
        }
        true
      }
      Value(Object(fields, loc~) as node) => {
        let schema = ctx.sch()
        let io = match ctx.input_type() {
          Some(t) =>
            match schema.types.get(t.name()) {
              Some(InputObject(io)) => Some(io)
              _ => None
            }
          None => None
        }
        guard io is Some(io) else {
          is_valid_value_node(ctx, node)
          return false
        }
        let field_map : Map[String, ObjectFieldNode] = Map([])
        for f in fields {
          field_map[f.name.value] = f
        }
        for fd in io.fields {
          if !field_map.contains(fd.name) &&
            fd.type_.is_non_null() &&
            fd.default_value is None {
            ctx.report(
              "Field \"\{io.name}.\{fd.name}\" of required type \"\{fd.type_}\" was not provided.",
              [loc],
            )
          }
        }
        if io.is_one_of {
          if field_map.length() != 1 {
            ctx.report(
              "OneOf Input Object \"\{io.name}\" must specify exactly one key.",
              [loc],
            )
          } else {
            for k, f in field_map {
              if f.value is Null(..) {
                ctx.report("Field \"\{io.name}.\{k}\" must be non-null.", [loc])
              }
            }
          }
        }
        true
      }
      ObjectField(f) => {
        if ctx.input_type() is None &&
          ctx.parent_input_type() is Some(pt) &&
          ctx.sch().types.get(pt.name()) is Some(InputObject(io)) {
          let suggestions = if ctx.hide_suggestions {
            []
          } else {
            suggestion_list(f.name.value, io.fields.map(x => x.name))
          }
          ctx.report(
            "Field \"\{f.name.value}\" is not defined by type \"\{io.name}\"." +
            did_you_mean(suggestions),
            [f.loc],
          )
        }
        true
      }
      Value(Null(loc~) as node) => {
        if ctx.input_type() is Some(NonNull(_) as t) {
          ctx.report(
            "Expected value of type \"\{t}\", found \{print_value(node)}.",
            [loc],
          )
        }
        true
      }
      Value(
        Enum(_, ..)
        | Int(_, ..)
        | Float(_, ..)
        | String(_, ..)
        | Boolean(_, ..) as node,
      ) => {
        is_valid_value_node(ctx, node)
        true
      }
      _ => true
    }
  })
}

///|
fn provided_required_arguments_on_directives_rule(ctx : Ctx) -> Rule {
  let required : Map[String, Array[(String, String)]] = Map([])
  for d in defined_directives(ctx) {
    required[d.name] = d.args
      .filter(a => a.type_.is_non_null() && a.default_value is None)
      .map(a => (a.name, a.type_.to_string()))
  }
  for def in ctx.doc.definitions {
    if def is Directive(d) {
      let reqs : Array[(String, String)] = []
      for a in d.arguments {
        if a.type_ is NonNull(_) && a.default_value is None {
          match reqs.search_by(r => r.0 == a.name.value) {
            Some(i) => reqs[i] = (a.name.value, print_type(a.type_))
            None => reqs.push((a.name.value, print_type(a.type_)))
          }
        }
      }
      required[d.name.value] = reqs
    }
  }
  rule(leave=n => {
    guard n is Directive(d) else { return }
    guard required.get(d.name.value) is Some(reqs) else { return }
    for r in reqs {
      if !d.arguments.iter().any(a => a.name.value == r.0) {
        ctx.report(
          "Directive \"@\{d.name.value}\" argument \"\{r.0}\" of type \"\{r.1}\" is required, but it was not provided.",
          [d.loc],
        )
      }
    }
  })
}

///|
fn provided_required_arguments_rule(ctx : Ctx) -> Rule {
  let on_directives = provided_required_arguments_on_directives_rule(ctx)
  rule(leave=n => {
    match n {
      Directive(_) => (on_directives.leave)(n)
      Field(f) => {
        guard ctx.field_def() is Some(fd) else { return }
        for a in fd.args {
          if !f.arguments.iter().any(x => x.name.value == a.name) &&
            a.type_.is_non_null() &&
            a.default_value is None {
            ctx.report(
              "Field \"\{fd.name}\" argument \"\{a.name}\" of type \"\{a.type_}\" is required, but it was not provided.",
              [f.loc],
            )
          }
        }
      }
      _ => ()
    }
  })
}

///|
fn variables_in_allowed_position_rule(ctx : Ctx) -> Rule {
  let defs : Map[String, VariableDefinitionNode] = Map([])
  rule(
    enter=n => {
      match n {
        Operation(_) => defs.clear()
        VariableDefinition(v) => defs[v.variable.value] = v
        _ => ()
      }
      true
    },
    leave=n => {
      guard n is Operation(o) else { return }
      let schema = ctx.sch()
      for u in ctx.recursive_variable_usages(o) {
        guard defs.get(u.name) is Some(def) && u.type_ is Some(location_type) else {
          continue
        }
        let var_type = schema.type_from_ast(def.type_)
        if var_type is Some(vt) {
          let allowed = if location_type is NonNull(inner) && !vt.is_non_null() {
            let has_default = def.default_value is Some(dv) && !(dv is Null(..))
            if !has_default && u.default_value is None {
              false
            } else {
              schema.is_type_sub_type_of(vt, inner)
            }
          } else {
            schema.is_type_sub_type_of(vt, location_type)
          }
          if !allowed {
            ctx.report(
              "Variable \"$\{u.name}\" of type \"\{vt}\" used in position expecting type \"\{location_type}\".",
              [def.loc, u.loc],
            )
          }
          if u.parent_type is Some(pt) &&
            schema.types.get(pt.name())
            is Some(InputObject({ is_one_of: true, .. })) &&
            pt is Named(_) &&
            !vt.is_non_null() {
            ctx.report(
              "Variable \"$\{u.name}\" is of type \"\{vt}\" but must be non-nullable to be used for OneOf Input Object \"\{pt}\".",
              [def.loc, u.loc],
            )
          }
        }
      }
    },
  )
}

///|
fn unique_input_field_names_rule(ctx : Ctx) -> Rule {
  let stack : Array[Map[String, NameNode]] = []
  let current : Array[Map[String, NameNode]] = [Map([])]
  rule(
    enter=n => {
      match n {
        Value(Object(_, ..)) => {
          stack.push(current[0])
          current[0] = Map([])
        }
        ObjectField(f) =>
          match current[0].get(f.name.value) {
            Some(prev) =>
              ctx.report(
                "There can be only one input field named \"\{f.name.value}\".",
                [prev.loc, f.name.loc],
              )
            None => current[0][f.name.value] = f.name
          }
        _ => ()
      }
      true
    },
    leave=n => {
      if n is Value(Object(_, ..)) {
        current[0] = stack.pop().unwrap_or(Map([]))
      }
    },
  )
}

///|
fn max_introspection_depth_rule(ctx : Ctx) -> Rule {
  let checked : Map[String, Int32] = Map([])
  let exceeded : Map[String, Int32] = Map([])
  fn check(
    node : SelectionNode,
    visited : Map[String, Int32],
    depth : Int32,
  ) -> Bool {
    match node {
      FragmentSpread(sp) => {
        let name = sp.name.value
        if exceeded.get(name) is Some(d) && d <= depth {
          return true
        }
        if (visited.get(name) is Some(d) && d >= depth) ||
          (checked.get(name) is Some(d) && d >= depth) {
          return false
        }
        guard ctx.fragments.get(name) is Some(fragment) else { return false }
        visited[name] = depth
        for child in fragment.selection_set.selections {
          if check(child, visited, depth) {
            exceeded[name] = depth
            return true
          }
        }
        checked[name] = depth
        false
      }
      Field(f) => {
        let mut depth = depth
        let n = f.name.value
        if n == "fields" ||
          n == "interfaces" ||
          n == "possibleTypes" ||
          n == "inputFields" {
          depth += 1
          if depth >= 3 {
            return true
          }
        }
        if f.selection_set is Some(s) {
          for child in s.selections {
            if check(child, visited, depth) {
              return true
            }
          }
        }
        false
      }
      InlineFragment(f) => {
        for child in f.selection_set.selections {
          if check(child, visited, depth) {
            return true
          }
        }
        false
      }
    }
  }

  rule(enter=n => {
    guard n is Field(f) else { return true }
    if f.name.value == "__schema" || f.name.value == "__type" {
      if check(Field(f), Map([]), 0) {
        ctx.report("Maximum introspection depth exceeded", [f.loc])
        return false
      }
    }
    true
  })
}

///|
fn specified_rules(ctx : Ctx) -> Array[Rule] {
  [
    executable_definitions_rule(ctx),
    unique_operation_names_rule(ctx),
    lone_anonymous_operation_rule(ctx),
    single_field_subscriptions_rule(ctx),
    known_type_names_rule(ctx),
    fragments_on_composite_types_rule(ctx),
    variables_are_input_types_rule(ctx),
    scalar_leafs_rule(ctx),
    fields_on_correct_type_rule(ctx),
    unique_fragment_names_rule(ctx),
    known_fragment_names_rule(ctx),
    no_unused_fragments_rule(ctx),
    possible_fragment_spreads_rule(ctx),
    no_fragment_cycles_rule(ctx),
    unique_variable_names_rule(ctx),
    no_undefined_variables_rule(ctx),
    no_unused_variables_rule(ctx),
    known_directives_rule(ctx),
    unique_directives_per_location_rule(ctx),
    known_argument_names_rule(ctx),
    unique_argument_names_rule(ctx),
    values_of_correct_type_rule(ctx),
    provided_required_arguments_rule(ctx),
    variables_in_allowed_position_rule(ctx),
    overlapping_fields_can_be_merged_rule(ctx),
    unique_input_field_names_rule(ctx),
    max_introspection_depth_rule(ctx),
  ]
}

///|
/// Validation options.
pub(all) struct ValidationOptions {
  /// Stop after this many errors (default 100, as graphql-js).
  max_errors : Int32
  /// Omit "Did you mean" suggestions (hides schema details from clients).
  hide_suggestions : Bool
}

///|
/// Validation options.
pub fn ValidationOptions::make(
  max_errors~ : Int32 = 100,
  hide_suggestions~ : Bool = false,
) -> ValidationOptions {
  { max_errors, hide_suggestions, }
}

///|
/// Validate an executable document against the schema with every rule of
/// the specification (graphql-js `validate` with `specifiedRules`). Errors
/// come in graphql-js order, with source locations.
pub fn validate(
  schema : GraphQLSchema,
  document : DocumentNode,
  options~ : ValidationOptions = ValidationOptions::make(),
) -> Array[GraphQLError] {
  let ctx = Ctx::new(
    Some(schema),
    document,
    options.max_errors,
    options.hide_suggestions,
  )
  ctx.run(specified_rules(ctx))
  ctx.errors
}
