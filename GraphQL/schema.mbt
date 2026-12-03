/// - **Overlay**: builder-values — GraphQLSchema: type map in graphql-js order, root types, directives, abstract-type lookups, and schema validation with graphql-js messages.

///|
/// A GraphQL schema (graphql-js `GraphQLSchema`). Build one with
/// `GraphQLSchema::make` from type definitions, or with
/// `GraphQLSchema::from_sdl` from SDL plus resolvers.
pub struct GraphQLSchema {
  description : String?
  query_type : String?
  mutation_type : String?
  subscription_type : String?
  /// All named types, in graphql-js type map order (built-in scalars and
  /// introspection types included).
  types : Map[String, NamedType]
  directives : Array[DirectiveDef]
  priv implementations : Map[String, Array[String]]
  priv interface_implementations : Map[String, Array[String]]
}

///|
priv struct OrderedNames {
  order : Array[String]
  set : Map[String, Bool]
}

///|
fn OrderedNames::new() -> OrderedNames {
  { order: [], set: Map([]), }
}

///|
fn OrderedNames::add(self : OrderedNames, name : String) -> Unit {
  if !self.set.contains(name) {
    self.set[name] = true
    self.order.push(name)
  }
}

///|
fn OrderedNames::remove(self : OrderedNames, name : String) -> Unit {
  if self.set.contains(name) {
    self.set.remove(name)
    match self.order.search(name) {
      Some(i) => self.order.remove(i) |> ignore
      None => ()
    }
  }
}

///|
/// graphql-js `collectReferencedTypes`.
fn collect_referenced(
  defs : Map[String, NamedType],
  name : String,
  set : OrderedNames,
) -> Unit raise GraphQLException {
  if set.set.contains(name) {
    return
  }
  guard defs.get(name) is Some(t) else {
    raise gql_error("Unknown type \"\{name}\".")
  }
  set.add(name)
  match t {
    Union(u) =>
      for m in u.types {
        collect_referenced(defs, m, set)
      }
    Object(_) | Interface(_) => {
      for i in t.interfaces() {
        collect_referenced(defs, i, set)
      }
      for f in t.fields() {
        collect_referenced(defs, f.type_.name(), set)
        for a in f.args {
          collect_referenced(defs, a.type_.name(), set)
        }
      }
    }
    InputObject(io) =>
      for f in io.fields {
        collect_referenced(defs, f.type_.name(), set)
      }
    _ => ()
  }
}

///|
/// Assemble a schema without validating it (graphql-js `new GraphQLSchema`
/// with `assumeValid`). `types` are the extra named types, in order.
fn GraphQLSchema::assemble(
  query : String?,
  mutation : String?,
  subscription : String?,
  types : Array[NamedType],
  directives : Array[DirectiveDef],
  description : String?,
) -> GraphQLSchema raise GraphQLException {
  let defs : Map[String, NamedType] = Map([])
  for s in specified_scalar_types() {
    defs[s.name] = Scalar(s)
  }
  for t in introspection_types() {
    defs[t.name()] = t
  }
  for t in types {
    defs[t.name()] = t
  }
  let set = OrderedNames::new()
  for t in types {
    set.add(t.name())
  }
  for t in types {
    set.remove(t.name())
    collect_referenced(defs, t.name(), set)
  }
  for r in [query, mutation, subscription] {
    if r is Some(r) {
      collect_referenced(defs, r, set)
    }
  }
  for d in directives {
    for a in d.args {
      collect_referenced(defs, a.type_.name(), set)
    }
  }
  collect_referenced(defs, "__Schema", set)
  let type_map : Map[String, NamedType] = Map([])
  for n in set.order {
    type_map[n] = defs[n]
  }
  let implementations : Map[String, Array[String]] = Map([])
  let interface_implementations : Map[String, Array[String]] = Map([])
  for _, t in type_map {
    match t {
      Object(o) =>
        for i in o.interfaces {
          match implementations.get(i) {
            Some(xs) => xs.push(o.name)
            None => implementations[i] = [o.name]
          }
        }
      Interface(o) =>
        for i in o.interfaces {
          match interface_implementations.get(i) {
            Some(xs) => xs.push(o.name)
            None => interface_implementations[i] = [o.name]
          }
        }
      _ => ()
    }
  }
  {
    description,
    query_type: query,
    mutation_type: mutation,
    subscription_type: subscription,
    types: type_map,
    directives,
    implementations,
    interface_implementations,
  }
}

///|
/// Build and validate a schema from type definitions. Root types and
/// `types` may reference each other by name; every referenced name must be
/// defined (built-in scalars and introspection types are always available).
/// `directives` defaults to the built-in directives. Raises with every
/// validation message (joined by blank lines) when the schema is invalid.
pub fn GraphQLSchema::make(
  query~ : ObjectType,
  mutation? : ObjectType,
  subscription? : ObjectType,
  types~ : ArrayView[NamedType] = [],
  directives? : ArrayView[DirectiveDef],
  description? : String,
) -> GraphQLSchema raise GraphQLException {
  let all : Array[NamedType] = types.to_owned()
  let push_root = (o : ObjectType) => {
    if !all.iter().any(t => t.name() == o.name) {
      all.push(Object(o))
    }
  }
  push_root(query)
  if mutation is Some(m) {
    push_root(m)
  }
  if subscription is Some(s) {
    push_root(s)
  }
  let dirs = match directives {
    Some(d) => d.to_owned()
    None => specified_directives()
  }
  let schema = GraphQLSchema::assemble(
    Some(query.name),
    mutation.map(m => m.name),
    subscription.map(s => s.name),
    all,
    dirs,
    description,
  )
  schema.assert_valid()
  schema
}

///|
/// Raise if `validate` reports errors.
pub fn GraphQLSchema::assert_valid(
  self : GraphQLSchema,
) -> Unit raise GraphQLException {
  let errors = self.validate()
  if errors.length() > 0 {
    raise gql_error(errors.map(e => e.message).join("\n\n"))
  }
}

///|
/// The named type `name`.
pub fn GraphQLSchema::get_type(
  self : GraphQLSchema,
  name : String,
) -> NamedType? {
  self.types.get(name)
}

///|
/// The directive `name`.
pub fn GraphQLSchema::get_directive(
  self : GraphQLSchema,
  name : String,
) -> DirectiveDef? {
  self.directives.iter().find_first(d => d.name == name)
}

///|
/// The root type name of an operation type.
pub fn GraphQLSchema::root_type(
  self : GraphQLSchema,
  op : OperationType,
) -> String? {
  match op {
    Query => self.query_type
    Mutation => self.mutation_type
    Subscription => self.subscription_type
  }
}

///|
/// The object types an abstract type can resolve to, in type map order.
pub fn GraphQLSchema::possible_types(
  self : GraphQLSchema,
  abstract_type : String,
) -> Array[String] {
  match self.types.get(abstract_type) {
    Some(Union(u)) => u.types
    Some(Interface(_)) => self.implementations.get(abstract_type).unwrap_or([])
    _ => []
  }
}

///|
/// Whether `maybe_sub` is a possible type of the abstract type, or an
/// interface implementing it.
pub fn GraphQLSchema::is_sub_type(
  self : GraphQLSchema,
  abstract_type : String,
  maybe_sub : String,
) -> Bool {
  match self.types.get(abstract_type) {
    Some(Union(u)) => u.types.contains(maybe_sub)
    Some(Interface(_)) =>
      self.implementations.get(abstract_type).unwrap_or([]).contains(maybe_sub) ||
      self.interface_implementations
      .get(abstract_type)
      .unwrap_or([])
      .contains(maybe_sub)
    _ => false
  }
}

///|
let typename_field : FieldDef = FieldDef::make(
  "__typename",
  TypeRef::non_null(TypeRef::string()),
  description="The name of the current Object type at runtime.",
)

///|
/// The field `name` of the composite type `parent`, including the meta
/// fields `__typename` (any composite type) and `__schema` / `__type`
/// (the query root), as graphql-js `getFieldDef` resolves them.
pub fn GraphQLSchema::field_def(
  self : GraphQLSchema,
  parent : String,
  name : String,
) -> FieldDef? {
  if name == "__typename" {
    return Some(typename_field)
  }
  if Some(parent) == self.query_type {
    if name == "__schema" {
      return Some(schema_meta_field())
    }
    if name == "__type" {
      return Some(type_meta_field())
    }
  }
  match self.types.get(parent) {
    Some(t) => t.field(name)
    None => None
  }
}

///|
/// Whether a type reference is a subtype of another (graphql-js
/// `isTypeSubTypeOf`).
pub fn GraphQLSchema::is_type_sub_type_of(
  self : GraphQLSchema,
  maybe_sub : TypeRef,
  super_type : TypeRef,
) -> Bool {
  if maybe_sub == super_type {
    return true
  }
  match super_type {
    NonNull(s) =>
      match maybe_sub {
        NonNull(m) => self.is_type_sub_type_of(m, s)
        _ => false
      }
    _ =>
      match maybe_sub {
        NonNull(m) => self.is_type_sub_type_of(m, super_type)
        List(m) =>
          match super_type {
            List(s) => self.is_type_sub_type_of(m, s)
            _ => false
          }
        Named(m) =>
          match super_type {
            Named(s) =>
              (self.types.get(s) is Some(t) && t.is_abstract()) &&
              self.types.get(m) is Some(Interface(_) | Object(_)) &&
              self.is_sub_type(s, m)
            _ => false
          }
      }
  }
}

///|
/// Whether two composite types can share a possible type (graphql-js
/// `doTypesOverlap`).
pub fn GraphQLSchema::do_types_overlap(
  self : GraphQLSchema,
  a : String,
  b : String,
) -> Bool {
  if a == b {
    return true
  }
  let a_abstract = self.types.get(a) is Some(t) && t.is_abstract()
  let b_abstract = self.types.get(b) is Some(t) && t.is_abstract()
  if a_abstract {
    if b_abstract {
      return self.possible_types(a).iter().any(t => self.is_sub_type(b, t))
    }
    return self.is_sub_type(a, b)
  }
  if b_abstract {
    return self.is_sub_type(b, a)
  }
  false
}

///|
fn GraphQLSchema::is_input_ref(self : GraphQLSchema, t : TypeRef) -> Bool {
  self.types.get(t.name()) is Some(n) && n.is_input()
}

///|
fn GraphQLSchema::is_output_ref(self : GraphQLSchema, t : TypeRef) -> Bool {
  self.types.get(t.name()) is Some(n) && n.is_output()
}

///|
fn is_valid_name(name : String) -> Bool {
  if name.length() == 0 || !is_name_start(code_unit(name, 0)) {
    return false
  }
  for i in 1..<name.length() {
    if !is_name_continue(code_unit(name, i)) {
      return false
    }
  }
  true
}

///|
/// Validate the schema as graphql-js `validateSchema` does: root types,
/// directive definitions, names, fields and arguments, interface
/// implementations, unions, enums and input objects (including `@oneOf`
/// rules and non-null input cycles). Returns every error found.
pub fn GraphQLSchema::validate(self : GraphQLSchema) -> Array[GraphQLError] {
  let errors : Array[GraphQLError] = []
  let report = (m : String) => errors.push(GraphQLError::make(m))
  // Root types.
  match self.query_type {
    None => report("Query root type must be provided.")
    Some(q) =>
      if !(self.types.get(q) is Some(Object(_))) {
        report("Query root type must be Object type, it cannot be \{q}.")
      }
  }
  if self.mutation_type is Some(m) && !(self.types.get(m) is Some(Object(_))) {
    report(
      "Mutation root type must be Object type if provided, it cannot be \{m}.",
    )
  }
  if self.subscription_type is Some(s) &&
    !(self.types.get(s) is Some(Object(_))) {
    report(
      "Subscription root type must be Object type if provided, it cannot be \{s}.",
    )
  }
  // Directives.
  for d in self.directives {
    validate_name(d.name, report)
    if d.locations.length() == 0 {
      report("Directive @\{d.name} must include 1 or more locations.")
    }
    for a in d.args {
      validate_name(a.name, report)
      if !self.is_input_ref(a.type_) {
        report(
          "The type of @\{d.name}(\{a.name}:) must be Input Type but got: \{a.type_}.",
        )
      }
      if a.type_.is_non_null() &&
        a.default_value is None &&
        a.deprecation_reason is Some(_) {
        report("Required argument @\{d.name}(\{a.name}:) cannot be deprecated.")
      }
    }
  }
  // Types.
  let visited_inputs : Map[String, Bool] = Map([])
  for name, t in self.types {
    if !name.has_prefix("__") {
      validate_name(name, report)
    }
    match t {
      Object(_) | Interface(_) => {
        self.validate_fields(t, report)
        self.validate_interfaces(t, report)
      }
      Union(u) => {
        if u.types.length() == 0 {
          report("Union type \{u.name} must define one or more member types.")
        }
        let seen : Map[String, Bool] = Map([])
        for m in u.types {
          if seen.contains(m) {
            report("Union type \{u.name} can only include type \{m} once.")
            continue
          }
          seen[m] = true
          if !(self.types.get(m) is Some(Object(_))) {
            report(
              "Union type \{u.name} can only include Object types, it cannot include \{m}.",
            )
          }
        }
      }
      Enum(e) => {
        if e.values.length() == 0 {
          report("Enum type \{e.name} must define one or more values.")
        }
        for v in e.values {
          validate_name(v.name, report)
        }
      }
      InputObject(io) => {
        if io.fields.length() == 0 {
          report("Input Object type \{io.name} must define one or more fields.")
        }
        for f in io.fields {
          validate_name(f.name, report)
          if !self.is_input_ref(f.type_) {
            report(
              "The type of \{io.name}.\{f.name} must be Input Type but got: \{f.type_}.",
            )
          }
          if f.type_.is_non_null() &&
            f.default_value is None &&
            f.deprecation_reason is Some(_) {
            report(
              "Required input field \{io.name}.\{f.name} cannot be deprecated.",
            )
          }
          if io.is_one_of {
            if f.type_.is_non_null() {
              report("OneOf input field \{io.name}.\{f.name} must be nullable.")
            }
            if f.default_value is Some(_) {
              report(
                "OneOf input field \{io.name}.\{f.name} cannot have a default value.",
              )
            }
          }
        }
        self.validate_input_cycles(io, visited_inputs, [], Map([]), report)
      }
      Scalar(_) => ()
    }
  }
  errors
}

///|
fn validate_name(name : String, report : (String) -> Unit) -> Unit {
  if name.has_prefix("__") {
    report(
      "Name \"\{name}\" must not begin with \"__\", which is reserved by GraphQL introspection.",
    )
  } else if !is_valid_name(name) {
    report("Names must only contain [_a-zA-Z0-9] but \"\{name}\" does not.")
  }
}

///|
fn GraphQLSchema::validate_fields(
  self : GraphQLSchema,
  t : NamedType,
  report : (String) -> Unit,
) -> Unit {
  let fields = t.fields()
  let tn = t.name()
  if fields.length() == 0 {
    report("Type \{tn} must define one or more fields.")
  }
  for f in fields {
    validate_name(f.name, report)
    if !self.is_output_ref(f.type_) {
      report(
        "The type of \{tn}.\{f.name} must be Output Type but got: \{f.type_}.",
      )
    }
    for a in f.args {
      validate_name(a.name, report)
      if !self.is_input_ref(a.type_) {
        report(
          "The type of \{tn}.\{f.name}(\{a.name}:) must be Input Type but got: \{a.type_}.",
        )
      }
      if a.type_.is_non_null() &&
        a.default_value is None &&
        a.deprecation_reason is Some(_) {
        report(
          "Required argument \{tn}.\{f.name}(\{a.name}:) cannot be deprecated.",
        )
      }
    }
  }
}

///|
fn GraphQLSchema::validate_interfaces(
  self : GraphQLSchema,
  t : NamedType,
  report : (String) -> Unit,
) -> Unit {
  let tn = t.name()
  let seen : Map[String, Bool] = Map([])
  for iname in t.interfaces() {
    guard self.types.get(iname) is Some(Interface(iface)) else {
      report(
        "Type \{tn} must only implement Interface types, it cannot implement \{iname}.",
      )
      continue
    }
    if tn == iname {
      report(
        "Type \{tn} cannot implement itself because it would create a circular reference.",
      )
      continue
    }
    if seen.contains(iname) {
      report("Type \{tn} can only implement \{iname} once.")
      continue
    }
    seen[iname] = true
    // Transitive interfaces.
    for transitive in iface.interfaces {
      if !t.interfaces().contains(transitive) {
        report(
          if transitive == tn {
            "Type \{tn} cannot implement \{iname} because it would create a circular reference."
          } else {
            "Type \{tn} must implement \{transitive} because it is implemented by \{iname}."
          },
        )
      }
    }
    // Fields.
    for ifield in iface.fields {
      guard t.field(ifield.name) is Some(tfield) else {
        report(
          "Interface field \{iname}.\{ifield.name} expected but \{tn} does not provide it.",
        )
        continue
      }
      if !self.is_type_sub_type_of(tfield.type_, ifield.type_) {
        report(
          "Interface field \{iname}.\{ifield.name} expects type \{ifield.type_} but \{tn}.\{ifield.name} is type \{tfield.type_}.",
        )
      }
      for iarg in ifield.args {
        guard tfield.arg(iarg.name) is Some(targ) else {
          report(
            "Interface field argument \{iname}.\{ifield.name}(\{iarg.name}:) expected but \{tn}.\{ifield.name} does not provide it.",
          )
          continue
        }
        if targ.type_ != iarg.type_ {
          report(
            "Interface field argument \{iname}.\{ifield.name}(\{iarg.name}:) expects type \{iarg.type_} but \{tn}.\{ifield.name}(\{iarg.name}:) is type \{targ.type_}.",
          )
        }
      }
      for targ in tfield.args {
        if ifield.arg(targ.name) is None &&
          targ.type_.is_non_null() &&
          targ.default_value is None {
          report(
            "Object field \{tn}.\{ifield.name} includes required argument \{targ.name} that is missing from the Interface field \{iname}.\{ifield.name}.",
          )
        }
      }
    }
  }
}

///|
fn GraphQLSchema::validate_input_cycles(
  self : GraphQLSchema,
  io : InputObjectType,
  visited : Map[String, Bool],
  path : Array[String],
  path_index : Map[String, Int32],
  report : (String) -> Unit,
) -> Unit {
  if visited.contains(io.name) {
    return
  }
  visited[io.name] = true
  path_index[io.name] = path.length()
  for f in io.fields {
    guard f.type_ is NonNull(Named(n)) &&
      self.types.get(n) is Some(InputObject(fio)) else {
      continue
    }
    path.push(f.name)
    match path_index.get(n) {
      None => self.validate_input_cycles(fio, visited, path, path_index, report)
      Some(start) => {
        let names = path[start:].to_owned().join(".")
        report(
          "Cannot reference Input Object \"\{n}\" within itself through a series of non-null fields: \"\{names}\".",
        )
      }
    }
    path.pop() |> ignore
  }
  path_index.remove(io.name)
}
