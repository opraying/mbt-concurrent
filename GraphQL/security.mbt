/// - **Overlay**: builder-values — Request limits for untrusted documents: source length, token count, selection depth, field complexity, aliases and introspection, with safe defaults.

///|
/// Limits applied to untrusted documents before execution. `None` disables
/// a limit. The defaults (`QueryLimits::default`) bound parse work (100 000
/// characters, 10 000 tokens), nesting (depth 15), total field cost (1 000)
/// and aliases (100 per operation).
pub(all) struct QueryLimits {
  /// Maximum document length in UTF-16 code units.
  max_document_length : Int32?
  /// Maximum number of lexical tokens (graphql-js `maxTokens`).
  max_tokens : Int32?
  /// Maximum field nesting depth of the executed operation (fragments are
  /// expanded; `{ a { b } }` has depth 2).
  max_depth : Int32?
  /// Maximum total cost of the executed operation; see
  /// `GraphQLSchema::complexity`.
  max_complexity : Int32?
  /// Maximum number of aliased fields in the executed operation.
  max_aliases : Int32?
  /// Whether `__schema` / `__type` may be queried.
  introspection : Bool
}

///|
/// Limits with safe defaults for public endpoints.
pub fn QueryLimits::default() -> QueryLimits {
  {
    max_document_length: Some(100000),
    max_tokens: Some(10000),
    max_depth: Some(15),
    max_complexity: Some(1000),
    max_aliases: Some(100),
    introspection: true,
  }
}

///|
/// No limits (trusted documents only).
pub fn QueryLimits::unlimited() -> QueryLimits {
  {
    max_document_length: None,
    max_tokens: None,
    max_depth: None,
    max_complexity: None,
    max_aliases: None,
    introspection: true,
  }
}

///|
/// Limits; unspecified ones take their `default()` value.
pub fn QueryLimits::make(
  max_document_length? : Int32?,
  max_tokens? : Int32?,
  max_depth? : Int32?,
  max_complexity? : Int32?,
  max_aliases? : Int32?,
  introspection~ : Bool = true,
) -> QueryLimits {
  let d = QueryLimits::default()
  {
    max_document_length: max_document_length.unwrap_or(d.max_document_length),
    max_tokens: max_tokens.unwrap_or(d.max_tokens),
    max_depth: max_depth.unwrap_or(d.max_depth),
    max_complexity: max_complexity.unwrap_or(d.max_complexity),
    max_aliases: max_aliases.unwrap_or(d.max_aliases),
    introspection,
  }
}

///|
/// The parse options enforcing the document size limits.
pub fn QueryLimits::parse_options(self : QueryLimits) -> ParseOptions {
  ParseOptions::make(
    max_tokens?=self.max_tokens,
    max_source_length?=self.max_document_length,
  )
}

///|
priv struct Measure {
  depth : Int32
  cost : Int32
  aliases : Int32
  introspection : Array[FieldNode]
}

///|
/// The multiplier a field applies to the cost of its selection: the value
/// of its `first`, `last`, `limit` or `take` argument when given
/// (literal or variable), else 1. This covers both lists and Relay
/// connections.
fn list_multiplier(f : FieldNode, variables : Map[String, Json]) -> Int32 {
  for a in f.arguments {
    let name = a.name.value
    if name == "first" || name == "last" || name == "limit" || name == "take" {
      let n = match a.value {
        Int(s, ..) =>
          match (@json.parse(s) catch { _ => Json::null() }) {
            Number(d, ..) if d < 1000000000.0 => d.to_int()
            _ => 1000000000
          }
        Variable(v, ..) =>
          match variables.get(v.value) {
            Some(Number(d, ..)) => d.to_int()
            _ => 1
          }
        _ => 1
      }
      return if n < 1 { 1 } else { n }
    }
  }
  1
}

///|
fn sat_add(a : Int32, b : Int32) -> Int32 {
  let s = a.to_int64() + b.to_int64()
  if s > 1000000000L {
    1000000000
  } else {
    s.to_int()
  }
}

///|
fn sat_mul(a : Int32, b : Int32) -> Int32 {
  let s = a.to_int64() * b.to_int64()
  if s > 1000000000L {
    1000000000
  } else {
    s.to_int()
  }
}

///|
fn GraphQLSchema::measure(
  self : GraphQLSchema,
  parent : String?,
  set : SelectionSetNode,
  fragments : Map[String, FragmentDefinitionNode],
  variables : Map[String, Json],
  visiting : Array[String],
) -> Measure {
  let mut depth = 0
  let mut cost = 0
  let mut aliases = 0
  let introspection = []
  let merge = (m : Measure) => {
    if m.depth > depth {
      depth = m.depth
    }
    cost = sat_add(cost, m.cost)
    aliases = sat_add(aliases, m.aliases)
    introspection.append(m.introspection)
  }
  for sel in set.selections {
    match sel {
      Field(f) => {
        if f.alias_ is Some(_) {
          aliases = sat_add(aliases, 1)
        }
        let name = f.name.value
        if name == "__schema" || name == "__type" {
          introspection.push(f)
        }
        let def = match parent {
          Some(p) => self.field_def(p, name)
          None => None
        }
        let own = match def {
          Some({ complexity: Some(c), .. }) => c
          _ => if name == "__typename" { 0 } else { 1 }
        }
        match f.selection_set {
          None => {
            if depth < 1 {
              depth = 1
            }
            cost = sat_add(cost, own)
          }
          Some(ss) => {
            let child_type = def.map(d => d.type_.name())
            let m = self.measure(child_type, ss, fragments, variables, visiting)
            let mult = list_multiplier(f, variables)
            if m.depth + 1 > depth {
              depth = m.depth + 1
            }
            cost = sat_add(cost, sat_add(own, sat_mul(m.cost, mult)))
            aliases = sat_add(aliases, m.aliases)
            introspection.append(m.introspection)
          }
        }
      }
      InlineFragment(f) => {
        let t = match f.type_condition {
          Some(tc) => Some(tc.value)
          None => parent
        }
        merge(self.measure(t, f.selection_set, fragments, variables, visiting))
      }
      FragmentSpread(s) => {
        let name = s.name.value
        if visiting.contains(name) {
          continue
        }
        guard fragments.get(name) is Some(fragment) else { continue }
        visiting.push(name)
        merge(
          self.measure(
            Some(fragment.type_condition.value),
            fragment.selection_set,
            fragments,
            variables,
            visiting,
          ),
        )
        visiting.pop() |> ignore
      }
    }
  }
  { depth, cost, aliases, introspection, }
}

///|
/// The depth and cost of an operation. Each field costs its `complexity`
/// (1 by default, 0 for `__typename`) plus the cost of its selection,
/// multiplied by the field's `first` / `last` / `limit` / `take`
/// argument (lists and connections). Fragments are expanded.
pub fn GraphQLSchema::complexity(
  self : GraphQLSchema,
  document : DocumentNode,
  operation : OperationDefinitionNode,
  variables~ : Map[String, Json] = Map([]),
) -> (Int32, Int32) {
  let fragments : Map[String, FragmentDefinitionNode] = Map([])
  for f in document.fragments() {
    fragments[f.name.value] = f
  }
  let m = self.measure(
    self.root_type(operation.operation),
    operation.selection_set,
    fragments,
    variables,
    [],
  )
  (m.depth, m.cost)
}

///|
/// Check the operation (`operation_name`, or the only one) against the
/// depth, complexity, alias and introspection limits. Returns the errors.
pub fn GraphQLSchema::check_limits(
  self : GraphQLSchema,
  document : DocumentNode,
  limits : QueryLimits,
  operation_name? : String,
  variables~ : Map[String, Json] = Map([]),
) -> Array[GraphQLError] {
  let ops = document.operations()
  let op = match operation_name {
    Some(n) => ops.iter().find_first(o => o.name is Some(on) && on.value == n)
    None => if ops.length() == 1 { Some(ops[0]) } else { None }
  }
  guard op is Some(op) else { return [] }
  let fragments : Map[String, FragmentDefinitionNode] = Map([])
  for f in document.fragments() {
    fragments[f.name.value] = f
  }
  let m = self.measure(
    self.root_type(op.operation),
    op.selection_set,
    fragments,
    variables,
    [],
  )
  let at = [SourceLocation::of(document.source, op.loc.start)]
  let errors = []
  let name = match op.name {
    Some(n) => "Operation \"\{n.value}\""
    None => "The operation"
  }
  if limits.max_depth is Some(max) && m.depth > max {
    errors.push(
      GraphQLError::make(
        "\{name} has depth \{m.depth}, which exceeds the maximum depth of \{max}.",
        locations=at,
        extensions={ "code": "DEPTH_LIMIT_EXCEEDED" },
      ),
    )
  }
  if limits.max_complexity is Some(max) && m.cost > max {
    errors.push(
      GraphQLError::make(
        "\{name} has complexity \{m.cost}, which exceeds the maximum complexity of \{max}.",
        locations=at,
        extensions={ "code": "COMPLEXITY_LIMIT_EXCEEDED" },
      ),
    )
  }
  if limits.max_aliases is Some(max) && m.aliases > max {
    errors.push(
      GraphQLError::make(
        "\{name} has \{m.aliases} aliases, which exceeds the maximum of \{max}.",
        locations=at,
        extensions={ "code": "ALIAS_LIMIT_EXCEEDED" },
      ),
    )
  }
  if !limits.introspection {
    for f in m.introspection {
      errors.push(
        GraphQLError::make(
          "GraphQL introspection is not allowed, but the query contained \{f.name.value}.",
          locations=[SourceLocation::of(document.source, f.loc.start)],
          extensions={ "code": "INTROSPECTION_DISABLED" },
        ),
      )
    }
  }
  errors
}

///|
/// Options of a full GraphQL request (`graphql`).
pub(all) struct RequestOptions {
  limits : QueryLimits
  validation : ValidationOptions
  execution : ExecutionOptions
}

///|
/// Request options: safe limits, suggestions shown, resolver errors
/// unmasked and unbounded resolver concurrency, unless given.
pub fn RequestOptions::make(
  limits~ : QueryLimits = QueryLimits::default(),
  hide_suggestions~ : Bool = false,
  max_errors~ : Int32 = 100,
  max_concurrency? : Int32,
  mask_errors~ : Bool = false,
) -> RequestOptions {
  {
    limits,
    validation: ValidationOptions::make(max_errors~, hide_suggestions~),
    execution: ExecutionOptions::make(
      hide_suggestions~,
      max_concurrency?,
      mask_errors~,
    ),
  }
}

///|
/// The request errors (syntax, validation, limits) of a document, or the
/// parsed document when it may be executed.
pub fn GraphQLSchema::prepare(
  self : GraphQLSchema,
  source : String,
  operation_name? : String,
  variables~ : Map[String, Json] = Map([]),
  options~ : RequestOptions = RequestOptions::make(),
) -> Result[DocumentNode, Array[GraphQLError]] {
  let document = parse(source, options=options.limits.parse_options()) catch {
    GraphQLException(e) => return Err([e])
  }
  let errors = validate(self, document, options=options.validation)
  if errors.length() > 0 {
    return Err(errors)
  }
  let errors = self.check_limits(
    document,
    options.limits,
    operation_name?,
    variables~,
  )
  if errors.length() > 0 {
    return Err(errors)
  }
  Ok(document)
}

///|
/// Parse, validate, check limits and execute a request (graphql-js
/// `graphql`). Request errors give a result without `data`.
pub async fn graphql(
  schema : GraphQLSchema,
  source : String,
  root_value~ : Json = Json::null(),
  context~ : @Layer.Context = @Layer.Context::empty(),
  variables~ : Map[String, Json] = Map([]),
  operation_name? : String,
  options~ : RequestOptions = RequestOptions::make(),
) -> ExecutionResult {
  match schema.prepare(source, operation_name?, variables~, options~) {
    Err(errors) => ExecutionResult::make(errors~)
    Ok(document) =>
      execute(
        schema,
        document,
        root_value~,
        context~,
        variables~,
        operation_name?,
        options=options.execution,
      )
  }
}
