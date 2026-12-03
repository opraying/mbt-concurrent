/// - **Overlay**: builder-values — Typed client operations (Effect `GraphQL`): query / mutation / subscription with Schema-typed variables and result, document templates rendered and sliced for aliased batching, `other_typename` and `enum_literals` schemas.

///|
/// A GraphQL document split into parts so that several copies can be
/// rendered into one aliased operation (Effect `DocumentTemplate`). In
/// `parts` arrays, odd indexes are names that get the slice prefix.
pub(all) struct DocumentTemplate {
  /// Variable definitions: name (without `$`) and type with default.
  variables : Array[TemplateVariable]
  /// Operation directives (parts).
  directives : Array[String]?
  /// Root selections.
  selections : Array[TemplateSelection]
  /// Fragment definitions.
  fragments : Array[TemplateFragment]
}

///|
/// A variable definition of a template.
pub(all) struct TemplateVariable {
  name : String
  body : String
}

///|
/// A root selection of a template: `alias: name body`. A selection without
/// `name` is a fragment spread or inline fragment.
pub(all) struct TemplateSelection {
  alias_ : String?
  name : String?
  body : Array[String]
}

///|
/// A fragment of a template. A fragment whose body has no prefixed parts
/// is shared by all slices.
pub(all) struct TemplateFragment {
  name : String
  body : Array[String]
}

///|
fn template_concat(left : String, right : String) -> String {
  let word = (c : Int32) => {
    c == '"' ||
    c == '-' ||
    c == '_' ||
    (c >= 'a' && c <= 'z') ||
    (c >= 'A' && c <= 'Z') ||
    (c >= '0' && c <= '9')
  }
  if left.length() > 0 &&
    right.length() > 0 &&
    word(left.code_unit_at(left.length() - 1).to_int()) &&
    word(right.code_unit_at(0).to_int()) {
    left + " " + right
  } else {
    left + right
  }
}

///|
fn template_concat_all(pieces : ArrayView[String]) -> String {
  let mut out = ""
  for p in pieces {
    out = template_concat(out, p)
  }
  out
}

///|
fn render_parts(parts : ArrayView[String], prefix : String) -> String {
  let sb = StringBuilder()
  for i, part in parts {
    if i % 2 == 1 {
      sb.write_string(prefix)
    }
    sb.write_string(part)
  }
  sb.to_string()
}

///|
fn is_shared_fragment(f : TemplateFragment) -> Bool {
  f.body.length() <= 1
}

///|
fn render_template(
  kind : String,
  name : String,
  t : DocumentTemplate,
  prefixes : ArrayView[String],
) -> String {
  let pieces = [kind, name]
  if t.variables.length() > 0 {
    let vars = []
    for prefix in prefixes {
      for v in t.variables {
        vars.push("$\{prefix}\{v.name}:\{v.body}")
      }
    }
    pieces.push("(\{template_concat_all(vars)})")
  } else {
    pieces.push("")
  }
  pieces.push(
    match t.directives {
      None => ""
      Some(d) => render_parts(d, "")
    },
  )
  let sels = []
  for prefix in prefixes {
    for s in t.selections {
      let key = if prefix == "" {
        s.alias_
      } else {
        Some(prefix + s.alias_.unwrap_or(s.name.unwrap_or("")))
      }
      let key_text = match key {
        Some(k) => k + ":"
        None => ""
      }
      sels.push(key_text + s.name.unwrap_or("") + render_parts(s.body, prefix))
    }
  }
  pieces.push("{\{template_concat_all(sels)}}")
  for f in t.fragments {
    let ps = if is_shared_fragment(f) { [""][:] } else { prefixes }
    for prefix in ps {
      pieces.push(
        template_concat_all([
          "fragment",
          prefix + f.name,
          render_parts(f.body, prefix),
        ]),
      )
    }
  }
  template_concat_all(pieces)
}

///|
fn kind_keyword(kind : OperationType) -> String {
  match kind {
    Query => "query"
    Mutation => "mutation"
    Subscription => "subscription"
  }
}

///|
/// Render a template as a single operation document (Effect
/// `joinTemplate`).
pub fn DocumentTemplate::join(
  self : DocumentTemplate,
  kind : OperationType,
  name : String,
) -> String {
  render_template(kind_keyword(kind), name, self, [""])
}

///|
/// Why the template cannot be rendered as slices, if it cannot.
pub fn DocumentTemplate::unsliceable_reason(self : DocumentTemplate) -> String? {
  if self.directives is Some(d) && d.length() > 1 {
    return Some("its operation directives reference variables")
  }
  if self.selections.iter().any(s => s.name is None) {
    return Some("it has a fragment spread or inline fragment at the root")
  }
  None
}

///|
/// Render one copy of the template per prefix in a single operation, every
/// root field aliased `<prefix><key>` and every variable and non-shared
/// fragment renamed `<prefix><name>` (Effect `renderSlices`).
pub fn DocumentTemplate::render_slices(
  self : DocumentTemplate,
  kind : OperationType,
  name : String,
  prefixes : ArrayView[String],
) -> String raise Failure {
  let shared = self.fragments.filter(is_shared_fragment).map(f => f.name)
  let mut collision = None
  for f in self.fragments {
    if is_shared_fragment(f) {
      continue
    }
    for prefix in prefixes {
      if collision is None && shared.contains(prefix + f.name) {
        collision = Some(prefix + f.name)
      }
    }
  }
  let reason = match self.unsliceable_reason() {
    Some(r) => Some(r)
    None =>
      collision.map(c => "fragment \{c} would collide with a shared fragment")
  }
  if reason is Some(r) {
    raise Failure("Cannot render slices of operation \{name}: \{r}")
  }
  render_template(kind_keyword(kind), name, self, prefixes)
}

///|
/// Split the result of a `render_slices` operation into one result per
/// prefix (Effect `splitSlices`). `None` when an error cannot be
/// attributed to a slice, or when there is no data.
pub fn DocumentTemplate::split_result(
  self : DocumentTemplate,
  result : ExecutionResult,
  prefixes : ArrayView[String],
) -> Array[ExecutionResult]? {
  let slice_errors : Array[Array[GraphQLError]] = Array::makei(
    prefixes.length(),
    _ => [],
  )
  for error in result.errors {
    guard error.path is Some(epath) && epath.get(0) is Some(Key(key)) else {
      return None
    }
    guard prefixes.search_by(p => key.has_prefix(p)) is Some(index) else {
      return None
    }
    let rest = key.unsafe_substring(
      start=prefixes[index].length(),
      end=key.length(),
    )
    let path = [PathSegment::Key(rest)]
    path.append(epath[1:].to_owned())
    slice_errors[index].push({ ..error, path: Some(path), })
  }
  guard result.data is Some(Object(data)) else { return None }
  Some(
    prefixes
    .iter()
    .mapi((i, prefix) => {
      let slice : Map[String, Json] = Map([])
      for s in self.selections {
        let key = s.alias_.unwrap_or(s.name.unwrap_or(""))
        if data.get(prefix + key) is Some(v) {
          slice[key] = v
        }
      }
      { ..result, data: Some(Json::object(slice)), errors: slice_errors[i], }
    })
    .collect(),
  )
}

///|
/// The document of an operation: source text or a template.
pub(all) enum OperationDocument {
  Source(String)
  Template(DocumentTemplate)
}

///|
/// A typed GraphQL operation (Effect `GraphQL.Operation`): kind, name,
/// document, the Schema of its variables and of its `data`, and its
/// middlewares.
pub struct Operation[V, R] {
  kind : OperationType
  name : String
  document : String
  template : DocumentTemplate?
  variables : @Schema.Schema[V]
  result : @Schema.Schema[R]
  middlewares : Array[GraphQLMiddleware]
}

///|
/// An operation of kind `kind`.
pub fn[V, R] Operation::make(
  kind : OperationType,
  name : String,
  document : OperationDocument,
  variables~ : @Schema.Schema[V],
  result~ : @Schema.Schema[R],
) -> Operation[V, R] {
  let (text, template) = match document {
    Source(s) => (s, None)
    Template(t) => (t.join(kind, name), Some(t))
  }
  { kind, name, document: text, template, variables, result, middlewares: [], }
}

///|
/// A query operation (Effect `GraphQL.query`).
pub fn[V, R] Operation::query(
  name : String,
  document : OperationDocument,
  variables~ : @Schema.Schema[V],
  result~ : @Schema.Schema[R],
) -> Operation[V, R] {
  Operation::make(Query, name, document, variables~, result~)
}

///|
/// A mutation operation (Effect `GraphQL.mutation`).
pub fn[V, R] Operation::mutation(
  name : String,
  document : OperationDocument,
  variables~ : @Schema.Schema[V],
  result~ : @Schema.Schema[R],
) -> Operation[V, R] {
  Operation::make(Mutation, name, document, variables~, result~)
}

///|
/// A subscription operation (Effect `GraphQL.subscription`).
pub fn[V, R] Operation::subscription(
  name : String,
  document : OperationDocument,
  variables~ : @Schema.Schema[V],
  result~ : @Schema.Schema[R],
) -> Operation[V, R] {
  Operation::make(Subscription, name, document, variables~, result~)
}

///|
/// The operation with `middleware` appended (Effect
/// `Operation.middleware`).
pub fn[V, R] Operation::middleware(
  self : Operation[V, R],
  middleware : GraphQLMiddleware,
) -> Operation[V, R] {
  { ..self, middlewares: [..self.middlewares, middleware], }
}

///|
/// The type-erased view of the operation used by groups and middlewares.
pub fn[V, R] Operation::erase(self : Operation[V, R]) -> AnyOperation {
  {
    kind: self.kind,
    name: self.name,
    document: self.document,
    template: self.template,
    middlewares: self.middlewares,
  }
}

///|
/// An operation without its Schemas (Effect `GraphQL.Any`).
pub(all) struct AnyOperation {
  kind : OperationType
  name : String
  document : String
  template : DocumentTemplate?
  middlewares : Array[GraphQLMiddleware]
}

///|
/// The variables Schema of an operation without variables: `()` encodes
/// as `{}`.
pub fn no_variables() -> @Schema.Schema[Unit] {
  @Schema.Schema::declare_(
    decode=_ => (),
    encode=_ => Json::object(Map([])),
    expected="no variables",
  )
}

///|
/// A `__typename` Schema accepting any string except `selected` (Effect
/// `otherTypename`): the fallback member of a union decoded by typename.
pub fn other_typename(selected : ArrayView[String]) -> @Schema.Schema[String] {
  let rejected = selected.to_owned()
  let names = rejected.map(s => "\"\{s}\"").join(", ")
  @Schema.Schema::string().filter(
    name => !rejected.contains(name),
    expected="otherTypename",
    message="Expected a __typename other than \{names}",
  )
}

///|
/// A Schema for a GraphQL enum that accepts any string, so values the
/// server adds later still decode (Effect `enumLiterals`).
pub fn enum_literals(literals : ArrayView[String]) -> @Schema.Schema[String] {
  let quoted = literals.iter().map(l => "\"\{l}\"").collect().join(", ")
  @Schema.Schema::string().annotate(
    title="enum(\{literals.iter().collect().join(" | ")})",
    description="One of \{quoted}, or any string the server adds later",
  )
}
