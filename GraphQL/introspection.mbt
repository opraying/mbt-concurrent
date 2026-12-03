/// - **Overlay**: builder-values — Introspection: the `__Schema`, `__Type`, `__Field`, `__InputValue`, `__EnumValue`, `__Directive` types and their resolvers, plus `introspection_query`.

///|
fn nn(t : TypeRef) -> TypeRef {
  TypeRef::non_null(t)
}

///|
fn nn_list_nn(name : String) -> TypeRef {
  nn(TypeRef::list(nn(Named(name))))
}

///|
fn opt_string(s : String?) -> Json {
  match s {
    Some(s) => Json::string(s)
    None => Json::null()
  }
}

///|
fn include_deprecated_arg(non_null : Bool) -> InputValueDef {
  InputValueDef::make(
    "includeDeprecated",
    if non_null {
      nn(TypeRef::boolean())
    } else {
      TypeRef::boolean()
    },
    default_value=Json::boolean(false),
  )
}

///|
fn include_deprecated(p : ResolveParams) -> Bool {
  p.args.get("includeDeprecated") is Some(True)
}

///|
fn filter_deprecated(items : Json, p : ResolveParams) -> Json {
  guard items is Array(xs) else { return items }
  if include_deprecated(p) {
    return items
  }
  Json::array(
    xs.filter(x => !(x is Object(m) && m.get("isDeprecated") is Some(True))),
  )
}

///|
fn GraphQLSchema::input_value_json(
  self : GraphQLSchema,
  v : InputValueDef,
) -> Json {
  let default_value = match v.default_value {
    None => Json::null()
    Some(d) =>
      match (self.ast_from_value(d, v.type_) catch { _ => None }) {
        Some(node) => Json::string(print_value(node))
        None => Json::null()
      }
  }
  {
    "name": Json::string(v.name),
    "description": opt_string(v.description),
    "type": Json::string(v.type_.to_string()),
    "defaultValue": default_value,
    "isDeprecated": Json::boolean(v.deprecation_reason is Some(_)),
    "deprecationReason": opt_string(v.deprecation_reason),
  }
}

///|
fn GraphQLSchema::field_json(self : GraphQLSchema, f : FieldDef) -> Json {
  {
    "name": Json::string(f.name),
    "description": opt_string(f.description),
    "args": Json::array(f.args.map(a => self.input_value_json(a))),
    "type": Json::string(f.type_.to_string()),
    "isDeprecated": Json::boolean(f.deprecation_reason is Some(_)),
    "deprecationReason": opt_string(f.deprecation_reason),
  }
}

///|
fn GraphQLSchema::directive_json(
  self : GraphQLSchema,
  d : DirectiveDef,
) -> Json {
  {
    "name": Json::string(d.name),
    "description": opt_string(d.description),
    "isRepeatable": Json::boolean(d.is_repeatable),
    "locations": Json::array(d.locations.map(x => Json::string(x))),
    "args": Json::array(d.args.map(a => self.input_value_json(a))),
    "isDeprecated": Json::boolean(d.deprecation_reason is Some(_)),
    "deprecationReason": opt_string(d.deprecation_reason),
  }
}

///|
/// The type reference an introspection `__Type` source denotes.
fn type_source(source : Json) -> TypeRef? {
  guard source is String(s) else { return None }
  Some(TypeRef::from_ast(parse_type(s))) catch {
    _ => None
  }
}

///|
fn type_resolver(f : (TypeRef, NamedType?, ResolveParams) -> Json) -> Resolver {
  fn(p) {
    match type_source(p.source) {
      Some(t) => f(t, p.info.schema.types.get(t.name()), p)
      None => Json::null()
    }
  }
}

///|
fn named_only(t : TypeRef, named : NamedType?) -> NamedType? {
  match t {
    Named(_) => named
    _ => None
  }
}

///|
fn schema_type() -> NamedType {
  Object(
    ObjectType::make(
      "__Schema",
      description="A GraphQL Schema defines the capabilities of a GraphQL server. It exposes all available types and directives on the server, as well as the entry points for query, mutation, and subscription operations.",
      fields=[
        FieldDef::make("description", TypeRef::string(), resolve=fn(p) {
          opt_string(p.info.schema.description)
        }),
        FieldDef::make(
          "types",
          nn_list_nn("__Type"),
          description="A list of all types supported by this server.",
          resolve=fn(p) {
            let out = []
            for name, _ in p.info.schema.types {
              out.push(Json::string(name))
            }
            Json::array(out)
          },
        ),
        FieldDef::make(
          "queryType",
          nn(Named("__Type")),
          description="The type that query operations will be rooted at.",
          resolve=fn(p) { opt_string(p.info.schema.query_type) },
        ),
        FieldDef::make(
          "mutationType",
          Named("__Type"),
          description="If this server supports mutation, the type that mutation operations will be rooted at.",
          resolve=fn(p) { opt_string(p.info.schema.mutation_type) },
        ),
        FieldDef::make(
          "subscriptionType",
          Named("__Type"),
          description="If this server support subscription, the type that subscription operations will be rooted at.",
          resolve=fn(p) { opt_string(p.info.schema.subscription_type) },
        ),
        FieldDef::make(
          "directives",
          nn_list_nn("__Directive"),
          description="A list of all directives supported by this server.",
          args=[include_deprecated_arg(true)],
          resolve=fn(p) {
            let s = p.info.schema
            filter_deprecated(
              Json::array(s.directives.map(d => s.directive_json(d))),
              p,
            )
          },
        ),
      ],
    ),
  )
}

///|
fn directive_type() -> NamedType {
  Object(
    ObjectType::make(
      "__Directive",
      description="A Directive provides a way to describe alternate runtime execution and type validation behavior in a GraphQL document.\n\nIn some cases, you need to provide options to alter GraphQL's execution behavior in ways field arguments will not suffice, such as conditionally including or skipping a field. Directives provide this by describing additional information to the executor.",
      fields=[
        FieldDef::make("name", nn(TypeRef::string())),
        FieldDef::make("description", TypeRef::string()),
        FieldDef::make("isRepeatable", nn(TypeRef::boolean())),
        FieldDef::make("locations", nn_list_nn("__DirectiveLocation")),
        FieldDef::make(
          "args",
          nn_list_nn("__InputValue"),
          args=[include_deprecated_arg(false)],
          resolve=fn(p) {
            guard p.source is Object(m) && m.get("args") is Some(a) else {
              Json::array([])
            }
            filter_deprecated(a, p)
          },
        ),
        FieldDef::make("isDeprecated", nn(TypeRef::boolean())),
        FieldDef::make("deprecationReason", TypeRef::string()),
      ],
    ),
  )
}

///|
fn type_type() -> NamedType {
  Object(
    ObjectType::make(
      "__Type",
      description="The fundamental unit of any GraphQL Schema is the type. There are many kinds of types in GraphQL as represented by the `__TypeKind` enum.\n\nDepending on the kind of a type, certain fields describe information about that type. Scalar types provide no information beyond a name, description and optional `specifiedByURL`, while Enum types provide their values. Object and Interface types provide the fields they describe. Abstract types, Union and Interface, provide the Object types possible at runtime. List and NonNull types compose other types.",
      fields=[
        FieldDef::make(
          "kind",
          nn(Named("__TypeKind")),
          resolve=type_resolver((t, named, _) => {
            match t {
              List(_) => Json::string("LIST")
              NonNull(_) => Json::string("NON_NULL")
              Named(_) =>
                match named {
                  Some(n) => Json::string(n.kind())
                  None => Json::null()
                }
            }
          }),
        ),
        FieldDef::make(
          "name",
          TypeRef::string(),
          resolve=type_resolver((t, named, _) => {
            match named_only(t, named) {
              Some(n) => Json::string(n.name())
              None => Json::null()
            }
          }),
        ),
        FieldDef::make(
          "description",
          TypeRef::string(),
          resolve=type_resolver((t, named, _) => {
            match named_only(t, named) {
              Some(n) => opt_string(n.description())
              None => Json::null()
            }
          }),
        ),
        FieldDef::make(
          "specifiedByURL",
          TypeRef::string(),
          resolve=type_resolver((t, named, _) => {
            match named_only(t, named) {
              Some(Scalar(s)) => opt_string(s.specified_by_url)
              _ => Json::null()
            }
          }),
        ),
        FieldDef::make(
          "fields",
          TypeRef::list(nn(Named("__Field"))),
          args=[include_deprecated_arg(false)],
          resolve=type_resolver((t, named, p) => {
            match named_only(t, named) {
              Some(Object(_) | Interface(_) as n) =>
                filter_deprecated(
                  Json::array(n.fields().map(f => p.info.schema.field_json(f))),
                  p,
                )
              _ => Json::null()
            }
          }),
        ),
        FieldDef::make(
          "interfaces",
          TypeRef::list(nn(Named("__Type"))),
          resolve=type_resolver((t, named, _) => {
            match named_only(t, named) {
              Some(Object(_) | Interface(_) as n) =>
                Json::array(n.interfaces().map(x => Json::string(x)))
              _ => Json::null()
            }
          }),
        ),
        FieldDef::make(
          "possibleTypes",
          TypeRef::list(nn(Named("__Type"))),
          resolve=type_resolver((t, named, p) => {
            match named_only(t, named) {
              Some(n) if n.is_abstract() =>
                Json::array(
                  p.info.schema
                  .possible_types(n.name())
                  .map(x => Json::string(x)),
                )
              _ => Json::null()
            }
          }),
        ),
        FieldDef::make(
          "enumValues",
          TypeRef::list(nn(Named("__EnumValue"))),
          args=[include_deprecated_arg(false)],
          resolve=type_resolver((t, named, p) => {
            match named_only(t, named) {
              Some(Enum(e)) =>
                filter_deprecated(
                  Json::array(
                    e.values.map(v => {
                      "name": Json::string(v.name),
                      "description": opt_string(v.description),
                      "isDeprecated": Json::boolean(
                        v.deprecation_reason is Some(_),
                      ),
                      "deprecationReason": opt_string(v.deprecation_reason),
                    }),
                  ),
                  p,
                )
              _ => Json::null()
            }
          }),
        ),
        FieldDef::make(
          "inputFields",
          TypeRef::list(nn(Named("__InputValue"))),
          args=[include_deprecated_arg(false)],
          resolve=type_resolver((t, named, p) => {
            match named_only(t, named) {
              Some(InputObject(io)) =>
                filter_deprecated(
                  Json::array(
                    io.fields.map(f => p.info.schema.input_value_json(f)),
                  ),
                  p,
                )
              _ => Json::null()
            }
          }),
        ),
        FieldDef::make(
          "ofType",
          Named("__Type"),
          resolve=type_resolver((t, _, _) => {
            match t {
              List(inner) | NonNull(inner) => Json::string(inner.to_string())
              Named(_) => Json::null()
            }
          }),
        ),
        FieldDef::make(
          "isOneOf",
          TypeRef::boolean(),
          resolve=type_resolver((t, named, _) => {
            match named_only(t, named) {
              Some(InputObject(io)) => Json::boolean(io.is_one_of)
              _ => Json::null()
            }
          }),
        ),
      ],
    ),
  )
}

///|
fn field_type() -> NamedType {
  Object(
    ObjectType::make(
      "__Field",
      description="Object and Interface types are described by a list of Fields, each of which has a name, potentially a list of arguments, and a return type.",
      fields=[
        FieldDef::make("name", nn(TypeRef::string())),
        FieldDef::make("description", TypeRef::string()),
        FieldDef::make(
          "args",
          nn_list_nn("__InputValue"),
          args=[include_deprecated_arg(false)],
          resolve=fn(p) {
            guard p.source is Object(m) && m.get("args") is Some(a) else {
              Json::array([])
            }
            filter_deprecated(a, p)
          },
        ),
        FieldDef::make("type", nn(Named("__Type"))),
        FieldDef::make("isDeprecated", nn(TypeRef::boolean())),
        FieldDef::make("deprecationReason", TypeRef::string()),
      ],
    ),
  )
}

///|
fn input_value_type() -> NamedType {
  Object(
    ObjectType::make(
      "__InputValue",
      description="Arguments provided to Fields or Directives and the input fields of an InputObject are represented as Input Values which describe their type and optionally a default value.",
      fields=[
        FieldDef::make("name", nn(TypeRef::string())),
        FieldDef::make("description", TypeRef::string()),
        FieldDef::make("type", nn(Named("__Type"))),
        FieldDef::make(
          "defaultValue",
          TypeRef::string(),
          description="A GraphQL-formatted string representing the default value for this input value.",
        ),
        FieldDef::make("isDeprecated", nn(TypeRef::boolean())),
        FieldDef::make("deprecationReason", TypeRef::string()),
      ],
    ),
  )
}

///|
fn enum_value_type() -> NamedType {
  Object(
    ObjectType::make(
      "__EnumValue",
      description="One possible value for a given Enum. Enum values are unique values, not a placeholder for a string or numeric value. However an Enum value is returned in a JSON response as a string.",
      fields=[
        FieldDef::make("name", nn(TypeRef::string())),
        FieldDef::make("description", TypeRef::string()),
        FieldDef::make("isDeprecated", nn(TypeRef::boolean())),
        FieldDef::make("deprecationReason", TypeRef::string()),
      ],
    ),
  )
}

///|
fn directive_location_type() -> NamedType {
  Enum(
    EnumType::make(
      "__DirectiveLocation",
      description="A Directive can be adjacent to many parts of the GraphQL language, a __DirectiveLocation describes one such possible adjacencies.",
      values=[
        EnumValueDef::make(
          "QUERY",
          description="Location adjacent to a query operation.",
        ),
        EnumValueDef::make(
          "MUTATION",
          description="Location adjacent to a mutation operation.",
        ),
        EnumValueDef::make(
          "SUBSCRIPTION",
          description="Location adjacent to a subscription operation.",
        ),
        EnumValueDef::make("FIELD", description="Location adjacent to a field."),
        EnumValueDef::make(
          "FRAGMENT_DEFINITION",
          description="Location adjacent to a fragment definition.",
        ),
        EnumValueDef::make(
          "FRAGMENT_SPREAD",
          description="Location adjacent to a fragment spread.",
        ),
        EnumValueDef::make(
          "INLINE_FRAGMENT",
          description="Location adjacent to an inline fragment.",
        ),
        EnumValueDef::make(
          "VARIABLE_DEFINITION",
          description="Location adjacent to a variable definition.",
        ),
        EnumValueDef::make(
          "SCHEMA",
          description="Location adjacent to a schema definition.",
        ),
        EnumValueDef::make(
          "SCALAR",
          description="Location adjacent to a scalar definition.",
        ),
        EnumValueDef::make(
          "OBJECT",
          description="Location adjacent to an object type definition.",
        ),
        EnumValueDef::make(
          "FIELD_DEFINITION",
          description="Location adjacent to a field definition.",
        ),
        EnumValueDef::make(
          "ARGUMENT_DEFINITION",
          description="Location adjacent to an argument definition.",
        ),
        EnumValueDef::make(
          "INTERFACE",
          description="Location adjacent to an interface definition.",
        ),
        EnumValueDef::make(
          "UNION",
          description="Location adjacent to a union definition.",
        ),
        EnumValueDef::make(
          "ENUM",
          description="Location adjacent to an enum definition.",
        ),
        EnumValueDef::make(
          "ENUM_VALUE",
          description="Location adjacent to an enum value definition.",
        ),
        EnumValueDef::make(
          "INPUT_OBJECT",
          description="Location adjacent to an input object type definition.",
        ),
        EnumValueDef::make(
          "INPUT_FIELD_DEFINITION",
          description="Location adjacent to an input object field definition.",
        ),
        EnumValueDef::make(
          "DIRECTIVE_DEFINITION",
          description="Location adjacent to a directive definition.",
        ),
      ],
    ),
  )
}

///|
fn type_kind_type() -> NamedType {
  Enum(
    EnumType::make(
      "__TypeKind",
      description="An enum describing what kind of type a given `__Type` is.",
      values=[
        EnumValueDef::make(
          "SCALAR",
          description="Indicates this type is a scalar.",
        ),
        EnumValueDef::make(
          "OBJECT",
          description="Indicates this type is an object. `fields` and `interfaces` are valid fields.",
        ),
        EnumValueDef::make(
          "INTERFACE",
          description="Indicates this type is an interface. `fields`, `interfaces`, and `possibleTypes` are valid fields.",
        ),
        EnumValueDef::make(
          "UNION",
          description="Indicates this type is a union. `possibleTypes` is a valid field.",
        ),
        EnumValueDef::make(
          "ENUM",
          description="Indicates this type is an enum. `enumValues` is a valid field.",
        ),
        EnumValueDef::make(
          "INPUT_OBJECT",
          description="Indicates this type is an input object. `inputFields` is a valid field.",
        ),
        EnumValueDef::make(
          "LIST",
          description="Indicates this type is a list. `ofType` is a valid field.",
        ),
        EnumValueDef::make(
          "NON_NULL",
          description="Indicates this type is a non-null. `ofType` is a valid field.",
        ),
      ],
    ),
  )
}

///|
/// Valid directive locations (graphql-js `DirectiveLocation`).
let directive_locations : Array[String] = [
  "QUERY", "MUTATION", "SUBSCRIPTION", "FIELD", "FRAGMENT_DEFINITION", "FRAGMENT_SPREAD",
  "INLINE_FRAGMENT", "VARIABLE_DEFINITION", "SCHEMA", "SCALAR", "OBJECT", "FIELD_DEFINITION",
  "ARGUMENT_DEFINITION", "INTERFACE", "UNION", "ENUM", "ENUM_VALUE", "INPUT_OBJECT",
  "INPUT_FIELD_DEFINITION", "DIRECTIVE_DEFINITION",
]

///|
/// The introspection types, in graphql-js `introspectionTypes` order.
pub fn introspection_types() -> Array[NamedType] {
  [
    schema_type(),
    directive_type(),
    directive_location_type(),
    type_type(),
    field_type(),
    input_value_type(),
    enum_value_type(),
    type_kind_type(),
  ]
}

///|
/// Whether `name` is an introspection type name.
pub fn is_introspection_type(name : String) -> Bool {
  name == "__Schema" ||
  name == "__Directive" ||
  name == "__DirectiveLocation" ||
  name == "__Type" ||
  name == "__Field" ||
  name == "__InputValue" ||
  name == "__EnumValue" ||
  name == "__TypeKind"
}

///|
fn schema_meta_field() -> FieldDef {
  FieldDef::make(
    "__schema",
    nn(Named("__Schema")),
    description="Access the current type schema of this server.",
    resolve=fn(_) { Json::object(Map([])) },
  )
}

///|
fn type_meta_field() -> FieldDef {
  FieldDef::make(
    "__type",
    Named("__Type"),
    description="Request the type information of a single type.",
    args=[InputValueDef::make("name", nn(TypeRef::string()))],
    resolve=fn(p) {
      match p.args.get("name") {
        Some(String(n)) if p.info.schema.types.contains(n) => Json::string(n)
        _ => Json::null()
      }
    },
  )
}

///|
/// The standard introspection query (graphql-js `getIntrospectionQuery`
/// with descriptions, `specifiedByURL`, `isRepeatable` and input value
/// deprecation).
pub fn introspection_query() -> String {
  (
    #|query IntrospectionQuery {
    #|  __schema {
    #|    queryType { name kind }
    #|    mutationType { name kind }
    #|    subscriptionType { name kind }
    #|    types {
    #|      ...FullType
    #|    }
    #|    directives {
    #|      name
    #|      description
    #|      isRepeatable
    #|      locations
    #|      args(includeDeprecated: true) {
    #|        ...InputValue
    #|      }
    #|    }
    #|  }
    #|}
    #|
    #|fragment FullType on __Type {
    #|  kind
    #|  name
    #|  description
    #|  specifiedByURL
    #|  isOneOf
    #|  fields(includeDeprecated: true) {
    #|    name
    #|    description
    #|    args(includeDeprecated: true) {
    #|      ...InputValue
    #|    }
    #|    type {
    #|      ...TypeRef
    #|    }
    #|    isDeprecated
    #|    deprecationReason
    #|  }
    #|  inputFields(includeDeprecated: true) {
    #|    ...InputValue
    #|  }
    #|  interfaces {
    #|    ...TypeRef
    #|  }
    #|  enumValues(includeDeprecated: true) {
    #|    name
    #|    description
    #|    isDeprecated
    #|    deprecationReason
    #|  }
    #|  possibleTypes {
    #|    ...TypeRef
    #|  }
    #|}
    #|
    #|fragment InputValue on __InputValue {
    #|  name
    #|  description
    #|  type { ...TypeRef }
    #|  defaultValue
    #|  isDeprecated
    #|  deprecationReason
    #|}
    #|
    #|fragment TypeRef on __Type {
    #|  kind
    #|  name
    #|  ofType {
    #|    kind
    #|    name
    #|    ofType {
    #|      kind
    #|      name
    #|      ofType {
    #|        kind
    #|        name
    #|        ofType {
    #|          kind
    #|          name
    #|          ofType {
    #|            kind
    #|            name
    #|            ofType {
    #|              kind
    #|              name
    #|              ofType {
    #|                kind
    #|                name
    #|                ofType {
    #|                  kind
    #|                  name
    #|                  ofType {
    #|                    kind
    #|                    name
    #|                  }
    #|                }
    #|              }
    #|            }
    #|          }
    #|        }
    #|      }
    #|    }
    #|  }
    #|}
  )
}
