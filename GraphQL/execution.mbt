/// - **Overlay**: raii-async — Operation execution: field collection, argument coercion, async resolvers (parallel for queries, serial for mutations), value completion with null propagation and error paths, and subscriptions.

///|
/// The result of executing an operation (graphql-js `ExecutionResult`, and
/// Effect `GraphQLProtocol.ExecutionResult` on the client side). `data` is
/// `None` when absent (request errors) and `Some(Json::null())` when null.
/// `status` and `headers` describe the HTTP response a client received.
#derive(Eq, @debug.Debug)
pub(all) struct ExecutionResult {
  data : Json?
  errors : Array[GraphQLError]
  extensions : Map[String, Json]?
  status : Int32?
  headers : Array[(String, String)]
}

///|
/// An execution result.
pub fn ExecutionResult::make(
  data? : Json,
  errors~ : ArrayView[GraphQLError] = [],
  extensions? : Map[String, Json],
  status? : Int32,
  headers~ : ArrayView[(String, String)] = [],
) -> ExecutionResult {
  {
    data,
    errors: errors.to_owned(),
    extensions,
    status,
    headers: headers.to_owned(),
  }
}

///|
/// The response JSON: `errors` (when any), then `data` (when present),
/// then `extensions`, as graphql-js orders them.
pub fn ExecutionResult::to_json(self : ExecutionResult) -> Json {
  let m : Map[String, Json] = Map([])
  if self.errors.length() > 0 {
    m["errors"] = Json::array(self.errors.map(e => e.to_json()))
  }
  if self.data is Some(d) {
    m["data"] = d
  }
  if self.extensions is Some(x) {
    m["extensions"] = Json::object(x)
  }
  Json::object(m)
}

///|
/// JSON form of the result.
pub impl ToJson for ExecutionResult with fn to_json(self) {
  ExecutionResult::to_json(self)
}

///|
/// Parse a GraphQL response body. Lenient: unknown keys are ignored; raises
/// when the body is not an object or `errors` is not a list.
pub fn ExecutionResult::from_json(
  json : Json,
) -> ExecutionResult raise GraphQLException {
  guard json is Object(m) else {
    raise gql_error("Expected a GraphQL response object")
  }
  let errors = match m.get("errors") {
    None | Some(Null) => []
    Some(Array(xs)) => xs.filter_map(GraphQLError::from_json)
    Some(_) => raise gql_error("Expected \"errors\" to be a list")
  }
  let extensions = match m.get("extensions") {
    Some(Object(x)) => Some(x)
    _ => None
  }
  { data: m.get("data"), errors, extensions, status: None, headers: [], }
}

///|
/// Field collection (graphql-js `collectFields`): the response keys of the
/// selection set for `runtime_type`, each with its field nodes, honouring
/// `@skip` / `@include` and fragment type conditions.
fn GraphQLSchema::collect_fields(
  self : GraphQLSchema,
  fragments : Map[String, FragmentDefinitionNode],
  variables : Map[String, Json],
  runtime_type : String,
  set : SelectionSetNode,
) -> Array[(String, Array[FieldNode])] {
  let out : Array[(String, Array[FieldNode])] = []
  let index : Map[String, Int32] = Map([])
  let visited : Map[String, Bool] = Map([])
  self.collect_fields_impl(
    fragments, variables, runtime_type, set, out, index, visited,
  )
  out
}

///|
fn GraphQLSchema::collect_fields_impl(
  self : GraphQLSchema,
  fragments : Map[String, FragmentDefinitionNode],
  variables : Map[String, Json],
  runtime_type : String,
  set : SelectionSetNode,
  out : Array[(String, Array[FieldNode])],
  index : Map[String, Int32],
  visited : Map[String, Bool],
) -> Unit {
  for sel in set.selections {
    match sel {
      Field(f) => {
        if !self.should_include(f.directives, variables) {
          continue
        }
        let key = f.response_key()
        match index.get(key) {
          Some(i) => out[i].1.push(f)
          None => {
            index[key] = out.length()
            out.push((key, [f]))
          }
        }
      }
      InlineFragment(f) => {
        if !self.should_include(f.directives, variables) ||
          !self.fragment_condition_matches(f.type_condition, runtime_type) {
          continue
        }
        self.collect_fields_impl(
          fragments,
          variables,
          runtime_type,
          f.selection_set,
          out,
          index,
          visited,
        )
      }
      FragmentSpread(s) => {
        let name = s.name.value
        if visited.contains(name) ||
          !self.should_include(s.directives, variables) {
          continue
        }
        visited[name] = true
        guard fragments.get(name) is Some(fragment) &&
          self.fragment_condition_matches(
            Some(fragment.type_condition),
            runtime_type,
          ) else {
          continue
        }
        self.collect_fields_impl(
          fragments,
          variables,
          runtime_type,
          fragment.selection_set,
          out,
          index,
          visited,
        )
      }
    }
  }
}

///|
fn GraphQLSchema::should_include(
  self : GraphQLSchema,
  directives : Array[DirectiveNode],
  variables : Map[String, Json],
) -> Bool {
  let check = (name : String) => {
    guard directives.iter().find_first(d => d.name.value == name) is Some(d) &&
      self.get_directive(name) is Some(def) else {
      return None
    }
    let values = self.argument_values(def.args, d.arguments, d.loc, variables) catch {
      _ => return None
    }
    values.get("if")
  }
  if check("skip") is Some(True) {
    return false
  }
  if check("include") is Some(False) {
    return false
  }
  true
}

///|
fn GraphQLSchema::fragment_condition_matches(
  self : GraphQLSchema,
  condition : NameNode?,
  runtime_type : String,
) -> Bool {
  guard condition is Some(c) else { return true }
  if c.value == runtime_type {
    return true
  }
  match self.types.get(c.value) {
    Some(t) if t.is_abstract() => self.is_sub_type(c.value, runtime_type)
    _ => false
  }
}

///|
fn located(
  message : String,
  locs : Array[Location],
  source : String,
) -> GraphQLException {
  GraphQLException(
    GraphQLError::make(
      message,
      locations=locs.map(l => SourceLocation::of(source, l.start)),
    ),
  )
}

///|
/// Coerce field or directive arguments (graphql-js `getArgumentValues`).
/// Error locations are left for the caller (relative offsets are in
/// `extensions` as none); messages match graphql-js.
fn GraphQLSchema::argument_values(
  self : GraphQLSchema,
  defs : Array[InputValueDef],
  nodes : Array[ArgumentNode],
  node_loc : Location,
  variables : Map[String, Json],
  source~ : String = "",
) -> Map[String, Json] raise GraphQLException {
  let out : Map[String, Json] = Map([])
  for def in defs {
    let arg_node = nodes.iter().find_first(a => a.name.value == def.name)
    guard arg_node is Some(arg) else {
      if def.default_value is Some(d) {
        out[def.name] = d
      } else if def.type_.is_non_null() {
        raise located(
          "Argument \"\{def.name}\" of required type \"\{def.type_}\" was not provided.",
          [node_loc],
          source,
        )
      }
      continue
    }
    let value_node = arg.value
    let mut is_null = value_node is Null(..)
    if value_node is Variable(vn, ..) {
      guard variables.get(vn.value) is Some(v) else {
        if def.default_value is Some(d) {
          out[def.name] = d
        } else if def.type_.is_non_null() {
          raise located(
            "Argument \"\{def.name}\" of required type \"\{def.type_}\" was provided the variable \"$\{vn.value}\" which was not provided a runtime value.",
            [value_node.loc()],
            source,
          )
        }
        continue
      }
      is_null = v is Null
    }
    if is_null && def.type_.is_non_null() {
      raise located(
        "Argument \"\{def.name}\" of non-null type \"\{def.type_}\" must not be null.",
        [value_node.loc()],
        source,
      )
    }
    match self.value_from_ast(value_node, def.type_, variables~) {
      Some(v) => out[def.name] = v
      None =>
        raise located(
          "Argument \"\{def.name}\" has invalid value \{print_value(value_node)}.",
          [value_node.loc()],
          source,
        )
    }
  }
  out
}

///|
/// Coerce the operation's variable values (graphql-js `getVariableValues`
/// with `maxErrors: 50`).
fn GraphQLSchema::variable_values(
  self : GraphQLSchema,
  defs : Array[VariableDefinitionNode],
  inputs : Map[String, Json],
  source : String,
  hide_suggestions : Bool,
) -> Result[Map[String, Json], Array[GraphQLError]] {
  let errors : Array[GraphQLError] = []
  let max_errors = 50
  let out : Map[String, Json] = Map([])
  let at = (l : Location) => [SourceLocation::of(source, l.start)]
  let mut aborted = false
  let push = (e : GraphQLError) => {
    if aborted {
      return
    }
    if errors.length() >= max_errors {
      errors.push(
        GraphQLError::make(
          "Too many errors processing variables, error limit reached. Execution aborted.",
        ),
      )
      aborted = true
      return
    }
    errors.push(e)
  }
  for def in defs {
    if aborted {
      break
    }
    let name = def.variable.value
    guard self.type_from_ast(def.type_) is Some(var_type) &&
      self.is_input_ref(var_type) else {
      push(
        GraphQLError::make(
          "Variable \"$\{name}\" expected value of type \"\{print_type(def.type_)}\" which cannot be used as an input type.",
          locations=at(def.type_.loc()),
        ),
      )
      continue
    }
    guard inputs.get(name) is Some(value) else {
      match def.default_value {
        Some(dv) =>
          if self.value_from_ast(dv, var_type) is Some(v) {
            out[name] = v
          }
        None =>
          if var_type.is_non_null() {
            push(
              GraphQLError::make(
                "Variable \"$\{name}\" of required type \"\{var_type}\" was not provided.",
                locations=at(def.loc),
              ),
            )
          }
      }
      continue
    }
    if value is Null && var_type.is_non_null() {
      push(
        GraphQLError::make(
          "Variable \"$\{name}\" of non-null type \"\{var_type}\" must not be null.",
          locations=at(def.loc),
        ),
      )
      continue
    }
    let coerced = self.coerce_input_value(
      Some(value),
      var_type,
      (path, invalid, e) => {
        let mut prefix = "Variable \"$\{name}\" got invalid value " +
          js_inspect(invalid)
        if path.length() > 0 {
          prefix = prefix + " at \"\{name}\{print_path_array(path)}\""
        }
        push({
          ..e,
          message: prefix + "; " + e.message,
          locations: at(def.loc),
        })
      },
      hide_suggestions~,
    )
    if coerced is Some(c) {
      out[name] = c
    }
  }
  if errors.length() == 0 {
    Ok(out)
  } else {
    Err(errors)
  }
}

///|
/// Execution options.
pub(all) struct ExecutionOptions {
  /// Hide "Did you mean" suggestions in variable coercion errors.
  hide_suggestions : Bool
  /// Maximum number of resolver tasks run at once per selection set
  /// (`None`: unbounded).
  max_concurrency : Int32?
  /// Report errors raised by resolvers that are not `GraphQLException`s as
  /// "Unexpected error." instead of their message, so internal details do
  /// not reach clients.
  mask_errors : Bool
}

///|
/// Execution options.
pub fn ExecutionOptions::make(
  hide_suggestions~ : Bool = false,
  max_concurrency? : Int32,
  mask_errors~ : Bool = false,
) -> ExecutionOptions {
  { hide_suggestions, max_concurrency, mask_errors, }
}

///|
priv struct Exec {
  schema : GraphQLSchema
  fragments : Map[String, FragmentDefinitionNode]
  root_value : Json
  context : @Layer.Context
  operation : OperationDefinitionNode
  variables : Map[String, Json]
  source : String
  max_concurrency : Int32?
  mask_errors : Bool
}

///|
/// A non-null field failed: the error propagates to the nearest nullable
/// parent.
priv suberror Bubble {
  Bubble(GraphQLError)
}

///|
fn Exec::locate(
  self : Exec,
  err : Error,
  field_nodes : Array[FieldNode],
  path : Array[PathSegment],
) -> GraphQLError {
  match err {
    Bubble(e) => e
    GraphQLException(e) =>
      if e.path is Some(_) {
        e
      } else {
        {
          ..e,
          locations: if e.locations.length() > 0 {
            e.locations
          } else {
            field_nodes.map(f => SourceLocation::of(self.source, f.loc.start))
          },
          path: Some(path),
        }
      }
    _ =>
      GraphQLError::make(
        if self.mask_errors {
          "Unexpected error."
        } else {
          error_message(err)
        },
        locations=field_nodes.map(f => {
          SourceLocation::of(self.source, f.loc.start)
        }),
        path~,
      )
  }
}

///|
fn push_path(
  path : Array[PathSegment],
  seg : PathSegment,
) -> Array[PathSegment] {
  let p = path.copy()
  p.push(seg)
  p
}

///|
/// Run sibling computations and merge their errors in order. A computation
/// that bubbles cuts off the errors of later siblings (as graphql-js does
/// when a non-null field fails), and the bubble is re-raised.
async fn Exec::run_ordered(
  self : Exec,
  tasks : Array[async (Array[GraphQLError]) -> Json],
  errors : Array[GraphQLError],
  serial : Bool,
) -> Array[Json] {
  let n = tasks.length()
  let buffers : Array[Array[GraphQLError]] = Array::makei(n, _ => [])
  let outcomes : Array[Result[Json, GraphQLError]] = if serial || n <= 1 {
    let out = []
    for i, t in tasks {
      let r = try t(buffers[i]) catch {
        Bubble(e) => Err(e)
        err => Err(GraphQLError::make(error_message(err)))
      } noraise {
        v => Ok(v)
      }
      out.push(r)
      if r is Err(_) {
        break
      }
    }
    out
  } else {
    let thunks : Array[async () -> Result[Json, GraphQLError]] = tasks.mapi((
      i,
      t,
    ) => {
      async fn() {
        try t(buffers[i]) catch {
          Bubble(e) => Err(e)
          err => Err(GraphQLError::make(error_message(err)))
        } noraise {
          v => Ok(v)
        }
      }
    })
    match self.max_concurrency {
      Some(c) => @async.all(thunks, max_concurrency=c)
      None => @async.all(thunks)
    }
  }
  let values = []
  for i, r in outcomes {
    errors.append(buffers[i])
    match r {
      Ok(v) => values.push(v)
      Err(e) => raise Bubble(e)
    }
  }
  values
}

///|
async fn Exec::execute_fields(
  self : Exec,
  parent_type : ObjectType,
  source : Json,
  path : Array[PathSegment],
  fields : Array[(String, Array[FieldNode])],
  errors : Array[GraphQLError],
  serial~ : Bool = false,
) -> Json {
  let keys : Array[String] = []
  let tasks : Array[async (Array[GraphQLError]) -> Json] = []
  for entry in fields {
    let (key, nodes) = entry
    guard self.schema.field_def(parent_type.name, nodes[0].name.value)
      is Some(def) else {
      continue
    }
    keys.push(key)
    tasks.push(async fn(errs) {
      self.execute_field(
        parent_type,
        def,
        source,
        nodes,
        push_path(path, Key(key)),
        errs,
      )
    })
  }
  let values = self.run_ordered(tasks, errors, serial)
  let out : Map[String, Json] = Map([])
  for i, k in keys {
    out[k] = values[i]
  }
  Json::object(out)
}

///|
async fn Exec::execute_field(
  self : Exec,
  parent_type : ObjectType,
  def : FieldDef,
  source : Json,
  nodes : Array[FieldNode],
  path : Array[PathSegment],
  errors : Array[GraphQLError],
) -> Json {
  let info : ResolveInfo = {
    field_name: def.name,
    field_nodes: nodes,
    return_type: def.type_,
    parent_type: parent_type.name,
    path,
    schema: self.schema,
    fragments: self.fragments,
    root_value: self.root_value,
    operation: self.operation,
    variable_values: self.variables,
  }
  let result = try {
    let args = self.schema.argument_values(
      def.args,
      nodes[0].arguments,
      nodes[0].loc,
      self.variables,
      source=self.source,
    )
    let resolved = match def.resolve {
      Some(r) => r({ source, args, context: self.context, info, })
      None =>
        if def.name == "__typename" {
          Json::string(parent_type.name)
        } else {
          match source {
            Object(m) => m.get(def.name).unwrap_or(Json::null())
            _ => Json::null()
          }
        }
    }
    Ok(self.complete_value(def.type_, nodes, info, path, resolved, errors))
  } catch {
    err => Err(self.locate(err, nodes, path))
  }
  match result {
    Ok(v) => v
    Err(e) => self.handle_field_error(e, def.type_, errors)
  }
}

///|
fn Exec::handle_field_error(
  self : Exec,
  e : GraphQLError,
  return_type : TypeRef,
  errors : Array[GraphQLError],
) -> Json raise Bubble {
  ignore(self)
  if return_type.is_non_null() {
    raise Bubble(e)
  }
  errors.push(e)
  Json::null()
}

///|
async fn Exec::complete_value(
  self : Exec,
  return_type : TypeRef,
  nodes : Array[FieldNode],
  info : ResolveInfo,
  path : Array[PathSegment],
  result : Json,
  errors : Array[GraphQLError],
) -> Json {
  match return_type {
    NonNull(inner) => {
      let completed = self.complete_value(
        inner, nodes, info, path, result, errors,
      )
      if completed is Null {
        raise gql_error(
          "Cannot return null for non-nullable field \{info.parent_type}.\{info.field_name}.",
        )
      }
      completed
    }
    _ if result is Null => Json::null()
    List(item) => {
      guard result is Array(items) else {
        raise gql_error(
          "Expected Iterable, but did not find one for field \"\{info.parent_type}.\{info.field_name}\".",
        )
      }
      let tasks : Array[async (Array[GraphQLError]) -> Json] = items.mapi((i, x) => {
        async fn(errs) {
          let item_path = push_path(path, Index(i))
          let r = Ok(self.complete_value(item, nodes, info, item_path, x, errs)) catch {
            err => Err(self.locate(err, nodes, item_path))
          }
          match r {
            Ok(v) => v
            Err(e) => self.handle_field_error(e, item, errs)
          }
        }
      })
      let leaf_items = self.schema.types.get(item.name()) is Some(t) &&
        t.is_leaf()
      Json::array(self.run_ordered(tasks, errors, leaf_items))
    }
    Named(name) =>
      match self.schema.types.get(name) {
        Some(Scalar(_) | Enum(_) as t) => {
          let serialized = leaf_serialize(t, result)
          if serialized is Null {
            raise gql_error(
              "Expected `\{name}.serialize(\{js_inspect(result)})` to return non-nullable value, returned: null",
            )
          }
          serialized
        }
        Some(Object(o)) =>
          self.complete_object(o, nodes, info, path, result, errors)
        Some(Interface(_) | Union(_) as t) => {
          let runtime = self.resolve_runtime_type(t, nodes, info, result)
          self.complete_object(runtime, nodes, info, path, result, errors)
        }
        _ =>
          raise gql_error(
            "Cannot complete value of unexpected output type: \{name}",
          )
      }
  }
}

///|
fn Exec::resolve_runtime_type(
  self : Exec,
  abstract_type : NamedType,
  nodes : Array[FieldNode],
  info : ResolveInfo,
  result : Json,
) -> ObjectType raise GraphQLException {
  let name = abstract_type.name()
  let resolver = match abstract_type {
    Interface(i) => i.resolve_type
    Union(u) => u.resolve_type
    _ => None
  }
  let runtime_name = match resolver {
    Some(f) => f(result, info)
    None => None
  }
  let runtime_name = match runtime_name {
    Some(n) => Some(n)
    None =>
      match result {
        Object(m) if m.get("__typename") is Some(String(n)) => Some(n)
        _ => {
          let mut found = None
          for pt in self.schema.possible_types(name) {
            if self.schema.types.get(pt)
              is Some(Object({ is_type_of: Some(f), .. })) &&
              f(result, info) {
              found = Some(pt)
              break
            }
          }
          found
        }
      }
  }
  let locs = nodes.map(f => f.loc)
  guard runtime_name is Some(rn) else {
    raise located(
      "Abstract type \"\{name}\" must resolve to an Object type at runtime for field \"\{info.parent_type}.\{info.field_name}\". Either the \"\{name}\" type should provide a \"resolveType\" function or each possible type should provide an \"isTypeOf\" function.",
      locs,
      self.source,
    )
  }
  match self.schema.types.get(rn) {
    None =>
      raise located(
        "Abstract type \"\{name}\" was resolved to a type \"\{rn}\" that does not exist inside the schema.",
        locs,
        self.source,
      )
    Some(Object(o)) => {
      if !self.schema.is_sub_type(name, rn) {
        raise located(
          "Runtime Object type \"\{rn}\" is not a possible type for \"\{name}\".",
          locs,
          self.source,
        )
      }
      o
    }
    Some(_) =>
      raise located(
        "Abstract type \"\{name}\" was resolved to a non-object type \"\{rn}\".",
        locs,
        self.source,
      )
  }
}

///|
async fn Exec::complete_object(
  self : Exec,
  object_type : ObjectType,
  nodes : Array[FieldNode],
  info : ResolveInfo,
  path : Array[PathSegment],
  result : Json,
  errors : Array[GraphQLError],
) -> Json {
  if object_type.is_type_of is Some(f) && !f(result, info) {
    raise located(
      "Expected value of type \"\{object_type.name}\" but got: \{js_inspect(result)}.",
      nodes.map(n => n.loc),
      self.source,
    )
  }
  let sub_fields : Array[(String, Array[FieldNode])] = []
  let index : Map[String, Int32] = Map([])
  let visited : Map[String, Bool] = Map([])
  for node in nodes {
    if node.selection_set is Some(ss) {
      self.schema.collect_fields_impl(
        self.fragments,
        self.variables,
        object_type.name,
        ss,
        sub_fields,
        index,
        visited,
      )
    }
  }
  self.execute_fields(object_type, result, path, sub_fields, errors)
}

///|
/// Select the operation and coerce variables (graphql-js
/// `buildExecutionContext`).
fn build_exec(
  schema : GraphQLSchema,
  document : DocumentNode,
  root_value : Json,
  context : @Layer.Context,
  variables : Map[String, Json],
  operation_name : String?,
  options : ExecutionOptions,
) -> Result[Exec, Array[GraphQLError]] {
  let mut operation : OperationDefinitionNode? = None
  let fragments : Map[String, FragmentDefinitionNode] = Map([])
  for def in document.definitions {
    match def {
      Operation(o) =>
        match operation_name {
          None => {
            if operation is Some(_) {
              return Err([
                GraphQLError::make(
                  "Must provide operation name if query contains multiple operations.",
                ),
              ])
            }
            operation = Some(o)
          }
          Some(n) =>
            if o.name is Some(on) && on.value == n {
              operation = Some(o)
            }
        }
      Fragment(f) => fragments[f.name.value] = f
      _ => ()
    }
  }
  guard operation is Some(op) else {
    return Err([
      GraphQLError::make(
        match operation_name {
          Some(n) => "Unknown operation named \"\{n}\"."
          None => "Must provide an operation."
        },
      ),
    ])
  }
  match
    schema.variable_values(
      op.variable_definitions,
      variables,
      document.source,
      options.hide_suggestions,
    ) {
    Err(errors) => Err(errors)
    Ok(coerced) =>
      Ok({
        schema,
        fragments,
        root_value,
        context,
        operation: op,
        variables: coerced,
        source: document.source,
        max_concurrency: options.max_concurrency,
        mask_errors: options.mask_errors,
      })
  }
}

///|
async fn Exec::execute_operation(self : Exec) -> ExecutionResult {
  let op = self.operation
  let errors : Array[GraphQLError] = []
  let root = match self.schema.root_type(op.operation) {
    Some(r) =>
      match self.schema.types.get(r) {
        Some(Object(o)) => Some(o)
        _ => None
      }
    None => None
  }
  guard root is Some(root_type) else {
    return ExecutionResult::make(data=Json::null(), errors=[
      GraphQLError::make(
        "Schema is not configured to execute \{op.operation.keyword()} operation.",
        locations=[SourceLocation::of(self.source, op.loc.start)],
      ),
    ])
  }
  let fields = self.schema.collect_fields(
    self.fragments,
    self.variables,
    root_type.name,
    op.selection_set,
  )
  let data = self.execute_fields(
    root_type,
    self.root_value,
    [],
    fields,
    errors,
    serial=op.operation is Mutation,
  ) catch {
    Bubble(e) => {
      errors.push(e)
      Json::null()
    }
    err => {
      errors.push(GraphQLError::make(error_message(err)))
      Json::null()
    }
  }
  ExecutionResult::make(data~, errors~)
}

///|
/// Execute an operation of a validated document (graphql-js `execute`).
/// Query fields resolve concurrently, mutation root fields one after
/// another. Field errors are collected with their paths and locations, and
/// a null in a non-null position propagates to the nearest nullable parent.
/// Request errors (unknown operation, invalid variables) produce a result
/// without `data`.
pub async fn execute(
  schema : GraphQLSchema,
  document : DocumentNode,
  root_value~ : Json = Json::null(),
  context~ : @Layer.Context = @Layer.Context::empty(),
  variables~ : Map[String, Json] = Map([]),
  operation_name? : String,
  options~ : ExecutionOptions = ExecutionOptions::make(),
) -> ExecutionResult {
  match
    build_exec(
      schema, document, root_value, context, variables, operation_name, options,
    ) {
    Err(errors) => ExecutionResult::make(errors~)
    Ok(exec) => exec.execute_operation()
  }
}

///|
/// The outcome of `subscribe`: a stream of execution results (one per source
/// event), or the request errors that prevented the subscription.
pub(all) enum SubscriptionResult {
  Events(@Stream.Stream[ExecutionResult, GraphQLError])
  Failed(ExecutionResult)
}

///|
/// Start a subscription (graphql-js `subscribe`): resolve the source event
/// stream of the single root field with its `subscribe` function, then
/// execute the selection set once per event with the event as root value.
pub async fn subscribe(
  schema : GraphQLSchema,
  document : DocumentNode,
  root_value~ : Json = Json::null(),
  context~ : @Layer.Context = @Layer.Context::empty(),
  variables~ : Map[String, Json] = Map([]),
  operation_name? : String,
  options~ : ExecutionOptions = ExecutionOptions::make(),
) -> SubscriptionResult {
  let exec = match
    build_exec(
      schema, document, root_value, context, variables, operation_name, options,
    ) {
    Err(errors) => return Failed(ExecutionResult::make(errors~))
    Ok(e) => e
  }
  let op = exec.operation
  let fail = (e : GraphQLError) => {
    SubscriptionResult::Failed(ExecutionResult::make(errors=[e]))
  }
  let root = match schema.subscription_type {
    Some(r) =>
      match schema.types.get(r) {
        Some(Object(o)) => Some(o)
        _ => None
      }
    None => None
  }
  guard root is Some(root_type) else {
    return fail(
      GraphQLError::make(
        "Schema is not configured to execute subscription operation.",
        locations=[SourceLocation::of(exec.source, op.loc.start)],
      ),
    )
  }
  let fields = schema.collect_fields(
    exec.fragments,
    exec.variables,
    root_type.name,
    op.selection_set,
  )
  guard fields.get(0) is Some((response_name, nodes)) else {
    return fail(GraphQLError::make("Subscription selected no fields."))
  }
  let field_name = nodes[0].name.value
  guard schema.field_def(root_type.name, field_name) is Some(def) else {
    return fail(
      GraphQLError::make(
        "The subscription field \"\{field_name}\" is not defined.",
        locations=nodes.map(n => SourceLocation::of(exec.source, n.loc.start)),
      ),
    )
  }
  let path = [PathSegment::Key(response_name)]
  let info : ResolveInfo = {
    field_name: def.name,
    field_nodes: nodes,
    return_type: def.type_,
    parent_type: root_type.name,
    path,
    schema,
    fragments: exec.fragments,
    root_value: exec.root_value,
    operation: op,
    variable_values: exec.variables,
  }
  let stream = try {
    let args = schema.argument_values(
      def.args,
      nodes[0].arguments,
      nodes[0].loc,
      exec.variables,
      source=exec.source,
    )
    match def.subscribe {
      Some(f) =>
        f({ source: exec.root_value, args, context: exec.context, info, })
      None =>
        raise gql_error(
          "Subscription field must return Async Iterable. Received: undefined.",
        )
    }
  } catch {
    err => return fail(exec.locate(err, nodes, path))
  }
  Events(
    stream.map_async(event => {
      let per_event = { ..exec, root_value: event, }
      @Concurrent.Outcome::Success(per_event.execute_operation())
    }),
  )
}
