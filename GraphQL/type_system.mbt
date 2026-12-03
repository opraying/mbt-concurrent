/// - **Overlay**: builder-values — GraphQL type system: type references, named types (scalar, object, interface, union, enum, input object), directives, and the built-in scalars and directives.

///|
/// A reference to a type: a named type, or a list / non-null wrapper.
#derive(Eq, Hash, @debug.Debug)
pub(all) enum TypeRef {
  Named(String)
  List(TypeRef)
  NonNull(TypeRef)
}

///|
/// `Name` as a type reference.
pub fn TypeRef::named(name : String) -> TypeRef {
  Named(name)
}

///|
/// `[T]`.
pub fn TypeRef::list(of : TypeRef) -> TypeRef {
  List(of)
}

///|
/// `T!` (a reference that is already non-null is returned as is).
pub fn TypeRef::non_null(of : TypeRef) -> TypeRef {
  match of {
    NonNull(_) => of
    _ => NonNull(of)
  }
}

///|
/// `String`.
pub fn TypeRef::string() -> TypeRef {
  Named("String")
}

///|
/// `Int`.
pub fn TypeRef::int() -> TypeRef {
  Named("Int")
}

///|
/// `Float`.
pub fn TypeRef::float() -> TypeRef {
  Named("Float")
}

///|
/// `Boolean`.
pub fn TypeRef::boolean() -> TypeRef {
  Named("Boolean")
}

///|
/// `ID`.
pub fn TypeRef::id() -> TypeRef {
  Named("ID")
}

///|
/// The innermost named type.
pub fn TypeRef::name(self : TypeRef) -> String {
  match self {
    Named(n) => n
    List(t) | NonNull(t) => t.name()
  }
}

///|
/// Whether the reference is `T!`.
pub fn TypeRef::is_non_null(self : TypeRef) -> Bool {
  self is NonNull(_)
}

///|
/// The nullable form of the reference.
pub fn TypeRef::nullable(self : TypeRef) -> TypeRef {
  match self {
    NonNull(t) => t
    t => t
  }
}

///|
/// The SDL form of the reference, e.g. `[String!]!`.
pub fn TypeRef::to_string(self : TypeRef) -> String {
  match self {
    Named(n) => n
    List(t) => "[" + t.to_string() + "]"
    NonNull(t) => t.to_string() + "!"
  }
}

///|
/// Show the SDL form.
pub impl Show for TypeRef with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
/// The reference a type AST node describes.
pub fn TypeRef::from_ast(node : TypeNode) -> TypeRef {
  match node {
    Named(n, ..) => Named(n.value)
    List(t, ..) => List(TypeRef::from_ast(t))
    NonNull(t, ..) => NonNull(TypeRef::from_ast(t))
  }
}

///|
/// A field resolver: computes a field's value from the parent value
/// (`source`), the coerced arguments, the request context and the
/// resolution info. It may raise; a `GraphQLException` keeps its message and
/// extensions, any other error becomes a field error with its message.
pub type Resolver = async (ResolveParams) -> Json

///|
/// A subscription source: the stream of events for a root subscription field.
pub type SubscribeFn = async (ResolveParams) -> @Stream.Stream[
  Json,
  GraphQLError,
]

///|
/// Picks the concrete object type name of an abstract (interface or union)
/// value; `None` falls back to the value's `__typename` key.
pub type TypeResolver = (Json, ResolveInfo) -> String?

///|
/// Everything a resolver receives.
pub(all) struct ResolveParams {
  source : Json
  args : Map[String, Json]
  context : @Layer.Context
  info : ResolveInfo
}

///|
/// The argument `name`, if given (after coercion, so defaults apply).
pub fn ResolveParams::arg(self : ResolveParams, name : String) -> Json? {
  self.args.get(name)
}

///|
/// Field resolution details (graphql-js `GraphQLResolveInfo`).
pub(all) struct ResolveInfo {
  field_name : String
  field_nodes : Array[FieldNode]
  return_type : TypeRef
  parent_type : String
  path : Array[PathSegment]
  schema : GraphQLSchema
  fragments : Map[String, FragmentDefinitionNode]
  root_value : Json
  operation : OperationDefinitionNode
  variable_values : Map[String, Json]
}

///|
/// A scalar type with its coercion functions (graphql-js `GraphQLScalarType`).
/// `serialize` turns a resolved value into a response value; `parse_value`
/// coerces a variable value; `parse_literal` coerces an AST literal (with the
/// operation's variables). Each raises to reject the value.
pub(all) struct ScalarType {
  name : String
  description : String?
  specified_by_url : String?
  serialize : (Json) -> Json raise
  parse_value : (Json) -> Json raise
  parse_literal : (ValueNode, Map[String, Json]?) -> Json raise
}

///|
/// A custom scalar. The coercions default to the identity (and an untyped
/// literal conversion), as graphql-js does for SDL-defined scalars.
pub fn ScalarType::make(
  name : String,
  description? : String,
  specified_by_url? : String,
  serialize? : (Json) -> Json raise,
  parse_value? : (Json) -> Json raise,
  parse_literal? : (ValueNode, Map[String, Json]?) -> Json raise,
) -> ScalarType {
  {
    name,
    description,
    specified_by_url,
    serialize: serialize.unwrap_or(v => v),
    parse_value: parse_value.unwrap_or(v => v),
    parse_literal: parse_literal.unwrap_or(value_from_ast_untyped),
  }
}

///|
/// An argument, input field or directive argument definition.
pub(all) struct InputValueDef {
  name : String
  description : String?
  type_ : TypeRef
  default_value : Json?
  deprecation_reason : String?
}

///|
/// An argument / input field. `default_value` is the coerced (internal) value.
pub fn InputValueDef::make(
  name : String,
  type_ : TypeRef,
  description? : String,
  default_value? : Json,
  deprecation_reason? : String,
) -> InputValueDef {
  { name, description, type_, default_value, deprecation_reason, }
}

///|
/// An output field of an object or interface type.
pub(all) struct FieldDef {
  name : String
  description : String?
  type_ : TypeRef
  args : Array[InputValueDef]
  resolve : Resolver?
  subscribe : SubscribeFn?
  deprecation_reason : String?
  complexity : Int32?
}

///|
/// An output field. Without `resolve`, the field reads the property of the
/// same name from the parent value. `complexity` overrides the field's cost
/// in the complexity limit (default 1).
pub fn FieldDef::make(
  name : String,
  type_ : TypeRef,
  description? : String,
  args~ : ArrayView[InputValueDef] = [],
  resolve? : Resolver,
  subscribe? : SubscribeFn,
  deprecation_reason? : String,
  complexity? : Int32,
) -> FieldDef {
  {
    name,
    description,
    type_,
    args: args.to_owned(),
    resolve,
    subscribe,
    deprecation_reason,
    complexity,
  }
}

///|
/// The same field with a resolver.
pub fn FieldDef::with_resolver(self : FieldDef, resolve : Resolver) -> FieldDef {
  { ..self, resolve: Some(resolve), }
}

///|
/// The argument definition `name`.
pub fn FieldDef::arg(self : FieldDef, name : String) -> InputValueDef? {
  for a in self.args {
    if a.name == name {
      return Some(a)
    }
  }
  None
}

///|
/// An object type.
pub(all) struct ObjectType {
  name : String
  description : String?
  fields : Array[FieldDef]
  interfaces : Array[String]
  is_type_of : ((Json, ResolveInfo) -> Bool)?
}

///|
/// An object type. `interfaces` names the interfaces it implements.
pub fn ObjectType::make(
  name : String,
  fields~ : ArrayView[FieldDef],
  description? : String,
  interfaces~ : ArrayView[String] = [],
  is_type_of? : (Json, ResolveInfo) -> Bool,
) -> ObjectType {
  {
    name,
    description,
    fields: fields.to_owned(),
    interfaces: interfaces.to_owned(),
    is_type_of,
  }
}

///|
/// An interface type.
pub(all) struct InterfaceType {
  name : String
  description : String?
  fields : Array[FieldDef]
  interfaces : Array[String]
  resolve_type : TypeResolver?
}

///|
/// An interface type.
pub fn InterfaceType::make(
  name : String,
  fields~ : ArrayView[FieldDef],
  description? : String,
  interfaces~ : ArrayView[String] = [],
  resolve_type? : TypeResolver,
) -> InterfaceType {
  {
    name,
    description,
    fields: fields.to_owned(),
    interfaces: interfaces.to_owned(),
    resolve_type,
  }
}

///|
/// A union type.
pub(all) struct UnionType {
  name : String
  description : String?
  types : Array[String]
  resolve_type : TypeResolver?
}

///|
/// A union of object types.
pub fn UnionType::make(
  name : String,
  types~ : ArrayView[String],
  description? : String,
  resolve_type? : TypeResolver,
) -> UnionType {
  { name, description, types: types.to_owned(), resolve_type, }
}

///|
/// One enum value. `value` is the internal value resolvers see and return
/// (the name as a string by default).
pub(all) struct EnumValueDef {
  name : String
  description : String?
  value : Json
  deprecation_reason : String?
}

///|
/// An enum value.
pub fn EnumValueDef::make(
  name : String,
  description? : String,
  value? : Json,
  deprecation_reason? : String,
) -> EnumValueDef {
  {
    name,
    description,
    value: value.unwrap_or(Json::string(name)),
    deprecation_reason,
  }
}

///|
/// An enum type.
pub(all) struct EnumType {
  name : String
  description : String?
  values : Array[EnumValueDef]
}

///|
/// An enum type.
pub fn EnumType::make(
  name : String,
  values~ : ArrayView[EnumValueDef],
  description? : String,
) -> EnumType {
  { name, description, values: values.to_owned(), }
}

///|
/// An enum type whose values are the given names.
pub fn EnumType::of_names(
  name : String,
  names : ArrayView[String],
  description? : String,
) -> EnumType {
  {
    name,
    description,
    values: names.to_owned().map(n => EnumValueDef::make(n)),
  }
}

///|
/// An input object type; `is_one_of` marks a `@oneOf` input object.
pub(all) struct InputObjectType {
  name : String
  description : String?
  fields : Array[InputValueDef]
  is_one_of : Bool
}

///|
/// An input object type.
pub fn InputObjectType::make(
  name : String,
  fields~ : ArrayView[InputValueDef],
  description? : String,
  is_one_of~ : Bool = false,
) -> InputObjectType {
  { name, description, fields: fields.to_owned(), is_one_of, }
}

///|
/// A named type.
pub(all) enum NamedType {
  Scalar(ScalarType)
  Object(ObjectType)
  Interface(InterfaceType)
  Union(UnionType)
  Enum(EnumType)
  InputObject(InputObjectType)
}

///|
/// The type's name.
pub fn NamedType::name(self : NamedType) -> String {
  match self {
    Scalar(t) => t.name
    Object(t) => t.name
    Interface(t) => t.name
    Union(t) => t.name
    Enum(t) => t.name
    InputObject(t) => t.name
  }
}

///|
/// The type's description.
pub fn NamedType::description(self : NamedType) -> String? {
  match self {
    Scalar(t) => t.description
    Object(t) => t.description
    Interface(t) => t.description
    Union(t) => t.description
    Enum(t) => t.description
    InputObject(t) => t.description
  }
}

///|
/// The introspection kind name: SCALAR, OBJECT, INTERFACE, UNION, ENUM or
/// INPUT_OBJECT.
pub fn NamedType::kind(self : NamedType) -> String {
  match self {
    Scalar(_) => "SCALAR"
    Object(_) => "OBJECT"
    Interface(_) => "INTERFACE"
    Union(_) => "UNION"
    Enum(_) => "ENUM"
    InputObject(_) => "INPUT_OBJECT"
  }
}

///|
/// Output fields of an object or interface type (empty otherwise).
pub fn NamedType::fields(self : NamedType) -> Array[FieldDef] {
  match self {
    Object(t) => t.fields
    Interface(t) => t.fields
    _ => []
  }
}

///|
/// The output field `name` of an object or interface type.
pub fn NamedType::field(self : NamedType, name : String) -> FieldDef? {
  for f in self.fields() {
    if f.name == name {
      return Some(f)
    }
  }
  None
}

///|
/// Interfaces an object or interface type implements.
pub fn NamedType::interfaces(self : NamedType) -> Array[String] {
  match self {
    Object(t) => t.interfaces
    Interface(t) => t.interfaces
    _ => []
  }
}

///|
/// Whether the type can appear in input positions.
pub fn NamedType::is_input(self : NamedType) -> Bool {
  self is (Scalar(_) | Enum(_) | InputObject(_))
}

///|
/// Whether the type can appear in output positions.
pub fn NamedType::is_output(self : NamedType) -> Bool {
  !(self is InputObject(_))
}

///|
/// Whether the type is a scalar or an enum.
pub fn NamedType::is_leaf(self : NamedType) -> Bool {
  self is (Scalar(_) | Enum(_))
}

///|
/// Whether the type is an object, interface or union.
pub fn NamedType::is_composite(self : NamedType) -> Bool {
  self is (Object(_) | Interface(_) | Union(_))
}

///|
/// Whether the type is an interface or union.
pub fn NamedType::is_abstract(self : NamedType) -> Bool {
  self is (Interface(_) | Union(_))
}

///|
/// A directive definition.
pub(all) struct DirectiveDef {
  name : String
  description : String?
  locations : Array[String]
  args : Array[InputValueDef]
  is_repeatable : Bool
  deprecation_reason : String?
}

///|
/// A directive definition. `locations` are DirectiveLocation names such as
/// `FIELD` or `FIELD_DEFINITION`.
pub fn DirectiveDef::make(
  name : String,
  locations~ : ArrayView[String],
  description? : String,
  args~ : ArrayView[InputValueDef] = [],
  is_repeatable~ : Bool = false,
  deprecation_reason? : String,
) -> DirectiveDef {
  {
    name,
    description,
    locations: locations.to_owned(),
    args: args.to_owned(),
    is_repeatable,
    deprecation_reason,
  }
}

// ---------------------------------------------------------------------------
// JavaScript-compatible formatting, used to reproduce graphql-js messages.

///|
/// A number formatted as JavaScript's `String(n)` does.
fn js_number(d : Double) -> String {
  if d != d {
    return "NaN"
  }
  if d == 1.0 / 0.0 {
    return "Infinity"
  }
  if d == -1.0 / 0.0 {
    return "-Infinity"
  }
  if d == d.floor() && d.abs() < 1.0e21 {
    if d == 0.0 {
      return "0"
    }
    if d.abs() < 9007199254740992.0 {
      return d.to_int64().to_string()
    }
  }
  let s = d.to_string()
  // MoonBit prints exponents as 1e+21 / 1e-7 like JavaScript; normalize
  // a trailing ".0" if one appears.
  if s.has_suffix(".0") {
    s.unsafe_substring(start=0, end=s.length() - 2)
  } else {
    s
  }
}

///|
/// A JSON value formatted as graphql-js `inspect` does.
fn js_inspect(v : Json) -> String {
  inspect_depth(v, 0)
}

///|
fn inspect_depth(v : Json, depth : Int32) -> String {
  match v {
    Null => "null"
    True => "true"
    False => "false"
    Number(n, ..) => js_number(n)
    String(s) => Json::string(s).stringify()
    Array(xs) => {
      if xs.length() == 0 {
        return "[]"
      }
      if depth + 1 > 2 {
        return "[Array]"
      }
      let len = if xs.length() < 10 { xs.length() } else { 10 }
      let items = []
      for i in 0..<len {
        items.push(inspect_depth(xs[i], depth + 1))
      }
      let remaining = xs.length() - len
      if remaining == 1 {
        items.push("... 1 more item")
      } else if remaining > 1 {
        items.push("... \{remaining} more items")
      }
      "[" + items.join(", ") + "]"
    }
    Object(m) => {
      if m.length() == 0 {
        return "{}"
      }
      if depth + 1 > 2 {
        return "[Object]"
      }
      let items = []
      for k, x in m {
        items.push(k + ": " + inspect_depth(x, depth + 1))
      }
      "{ " + items.join(", ") + " }"
    }
  }
}

///|
fn gql_error(message : String) -> GraphQLException {
  GraphQLException(GraphQLError::make(message))
}

///|
fn is_integer(d : Double) -> Bool {
  d == d && d.abs() != 1.0 / 0.0 && d == d.floor()
}

///|
fn is_finite(d : Double) -> Bool {
  d == d && d.abs() != 1.0 / 0.0
}

///|
fn js_to_number(s : String) -> Double? {
  // JavaScript Number(s) for the common numeric forms.
  let t = s.trim().to_owned()
  if t == "" {
    return Some(0.0)
  }
  try @json.parse(t) catch {
    _ => None
  } noraise {
    Number(n, ..) => Some(n)
    _ => None
  }
}

///|
fn int_scalar() -> ScalarType {
  {
    name: "Int",
    description: Some(
      "The `Int` scalar type represents non-fractional signed whole numeric values. Int can represent values between -(2^31) and 2^31 - 1.",
    ),
    specified_by_url: None,
    serialize: v => {
      let num : Double? = match v {
        True => Some(1.0)
        False => Some(0.0)
        Number(n, ..) => Some(n)
        String(s) if s != "" => js_to_number(s)
        _ => None
      }
      match num {
        Some(n) if is_integer(n) => {
          if n > 2147483647.0 || n < -2147483648.0 {
            raise gql_error(
              "Int cannot represent non 32-bit signed integer value: " +
              js_inspect(v),
            )
          }
          Json::number(n)
        }
        _ =>
          raise gql_error(
            "Int cannot represent non-integer value: " + js_inspect(v),
          )
      }
    },
    parse_value: v => {
      match v {
        Number(n, ..) if is_integer(n) => {
          if n > 2147483647.0 || n < -2147483648.0 {
            raise gql_error(
              "Int cannot represent non 32-bit signed integer value: " +
              js_number(n),
            )
          }
          v
        }
        _ =>
          raise gql_error(
            "Int cannot represent non-integer value: " + js_inspect(v),
          )
      }
    },
    parse_literal: (node, _) => {
      match node {
        Int(s, ..) => {
          let n = @json.parse(s) catch { _ => Json::number(0.0) }
          let d = match n {
            Number(d, ..) => d
            _ => 0.0
          }
          if d > 2147483647.0 || d < -2147483648.0 {
            raise gql_error(
              "Int cannot represent non 32-bit signed integer value: " + s,
            )
          }
          Json::number(d)
        }
        _ =>
          raise gql_error(
            "Int cannot represent non-integer value: " + print_value(node),
          )
      }
    },
  }
}

///|
fn float_scalar() -> ScalarType {
  {
    name: "Float",
    description: Some(
      "The `Float` scalar type represents signed double-precision fractional values as specified by [IEEE 754](https://en.wikipedia.org/wiki/IEEE_floating_point).",
    ),
    specified_by_url: None,
    serialize: v => {
      let num : Double? = match v {
        True => Some(1.0)
        False => Some(0.0)
        Number(n, ..) => Some(n)
        String(s) if s != "" => js_to_number(s)
        _ => None
      }
      match num {
        Some(n) if is_finite(n) => Json::number(n)
        _ =>
          raise gql_error(
            "Float cannot represent non numeric value: " + js_inspect(v),
          )
      }
    },
    parse_value: v => {
      match v {
        Number(n, ..) if is_finite(n) => v
        _ =>
          raise gql_error(
            "Float cannot represent non numeric value: " + js_inspect(v),
          )
      }
    },
    parse_literal: (node, _) => {
      match node {
        Int(s, ..) | Float(s, ..) =>
          @json.parse(s) catch {
            _ => Json::number(0.0)
          }
        _ =>
          raise gql_error(
            "Float cannot represent non numeric value: " + print_value(node),
          )
      }
    },
  }
}

///|
fn string_scalar() -> ScalarType {
  {
    name: "String",
    description: Some(
      "The `String` scalar type represents textual data, represented as UTF-8 character sequences. The String type is most often used by GraphQL to represent free-form human-readable text.",
    ),
    specified_by_url: None,
    serialize: v => {
      match v {
        String(_) => v
        True => Json::string("true")
        False => Json::string("false")
        Number(n, ..) if is_finite(n) => Json::string(js_number(n))
        _ => raise gql_error("String cannot represent value: " + js_inspect(v))
      }
    },
    parse_value: v => {
      match v {
        String(_) => v
        _ =>
          raise gql_error(
            "String cannot represent a non string value: " + js_inspect(v),
          )
      }
    },
    parse_literal: (node, _) => {
      match node {
        String(s, ..) => Json::string(s)
        _ =>
          raise gql_error(
            "String cannot represent a non string value: " + print_value(node),
          )
      }
    },
  }
}

///|
fn boolean_scalar() -> ScalarType {
  {
    name: "Boolean",
    description: Some("The `Boolean` scalar type represents `true` or `false`."),
    specified_by_url: None,
    serialize: v => {
      match v {
        True | False => v
        Number(n, ..) if is_finite(n) => Json::boolean(n != 0.0)
        _ =>
          raise gql_error(
            "Boolean cannot represent a non boolean value: " + js_inspect(v),
          )
      }
    },
    parse_value: v => {
      match v {
        True | False => v
        _ =>
          raise gql_error(
            "Boolean cannot represent a non boolean value: " + js_inspect(v),
          )
      }
    },
    parse_literal: (node, _) => {
      match node {
        Boolean(b, ..) => Json::boolean(b)
        _ =>
          raise gql_error(
            "Boolean cannot represent a non boolean value: " + print_value(node),
          )
      }
    },
  }
}

///|
fn id_scalar() -> ScalarType {
  {
    name: "ID",
    description: Some(
      "The `ID` scalar type represents a unique identifier, often used to refetch an object or as key for a cache. The ID type appears in a JSON response as a String; however, it is not intended to be human-readable. When expected as an input type, any string (such as `\"4\"`) or integer (such as `4`) input value will be accepted as an ID.",
    ),
    specified_by_url: None,
    serialize: v => {
      match v {
        String(_) => v
        Number(n, ..) if is_integer(n) => Json::string(js_number(n))
        _ => raise gql_error("ID cannot represent value: " + js_inspect(v))
      }
    },
    parse_value: v => {
      match v {
        String(_) => v
        Number(n, ..) if is_integer(n) => Json::string(js_number(n))
        _ => raise gql_error("ID cannot represent value: " + js_inspect(v))
      }
    },
    parse_literal: (node, _) => {
      match node {
        String(s, ..) | Int(s, ..) => Json::string(s)
        _ =>
          raise gql_error(
            "ID cannot represent a non-string and non-integer value: " +
            print_value(node),
          )
      }
    },
  }
}

///|
/// The five built-in scalars, in graphql-js `specifiedScalarTypes` order.
pub fn specified_scalar_types() -> Array[ScalarType] {
  [string_scalar(), int_scalar(), float_scalar(), boolean_scalar(), id_scalar()]
}

///|
/// Whether `name` is a built-in scalar.
pub fn is_specified_scalar(name : String) -> Bool {
  name == "String" ||
  name == "Int" ||
  name == "Float" ||
  name == "Boolean" ||
  name == "ID"
}

///|
let default_deprecation_reason = "No longer supported"

///|
/// The built-in directives (`@include`, `@skip`, `@deprecated`,
/// `@specifiedBy`, `@oneOf`), in graphql-js `specifiedDirectives` order.
pub fn specified_directives() -> Array[DirectiveDef] {
  [
    DirectiveDef::make(
      "include",
      description="Directs the executor to include this field or fragment only when the `if` argument is true.",
      locations=["FIELD", "FRAGMENT_SPREAD", "INLINE_FRAGMENT"],
      args=[
        InputValueDef::make(
          "if",
          TypeRef::non_null(TypeRef::boolean()),
          description="Included when true.",
        ),
      ],
    ),
    DirectiveDef::make(
      "skip",
      description="Directs the executor to skip this field or fragment when the `if` argument is true.",
      locations=["FIELD", "FRAGMENT_SPREAD", "INLINE_FRAGMENT"],
      args=[
        InputValueDef::make(
          "if",
          TypeRef::non_null(TypeRef::boolean()),
          description="Skipped when true.",
        ),
      ],
    ),
    DirectiveDef::make(
      "deprecated",
      description="Marks an element of a GraphQL schema as no longer supported.",
      locations=[
        "FIELD_DEFINITION", "ARGUMENT_DEFINITION", "INPUT_FIELD_DEFINITION", "ENUM_VALUE",
        "DIRECTIVE_DEFINITION",
      ],
      args=[
        InputValueDef::make(
          "reason",
          TypeRef::string(),
          description="Explains why this element was deprecated, usually also including a suggestion for how to access supported similar data. Formatted using the Markdown syntax, as specified by [CommonMark](https://commonmark.org/).",
          default_value=Json::string(default_deprecation_reason),
        ),
      ],
    ),
    DirectiveDef::make(
      "specifiedBy",
      description="Exposes a URL that specifies the behavior of this scalar.",
      locations=["SCALAR"],
      args=[
        InputValueDef::make(
          "url",
          TypeRef::non_null(TypeRef::string()),
          description="The URL that specifies the behavior of this scalar.",
        ),
      ],
    ),
    DirectiveDef::make(
      "oneOf",
      description="Indicates exactly one field must be supplied and this field must not be `null`.",
      locations=["INPUT_OBJECT"],
    ),
  ]
}

///|
/// Whether `name` is a built-in directive.
pub fn is_specified_directive(name : String) -> Bool {
  name == "include" ||
  name == "skip" ||
  name == "deprecated" ||
  name == "specifiedBy" ||
  name == "oneOf"
}
