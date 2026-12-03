/// - **Overlay**: sum-view — GraphQL document AST (October 2021 spec plus executable descriptions and @oneOf), mirroring graphql-js node kinds.

///|
/// Half-open UTF-16 offset range of a node in its source text.
#derive(Eq, @debug.Debug)
pub(all) struct Location {
  start : Int32
  end_ : Int32
}

///|
/// A name token (graphql-js `NameNode`).
#derive(Eq, @debug.Debug)
pub(all) struct NameNode {
  value : String
  loc : Location
}

///|
/// The three operation types.
#derive(Eq, @debug.Debug)
pub(all) enum OperationType {
  Query
  Mutation
  Subscription
}

///|
/// The keyword of an operation type: `query`, `mutation` or `subscription`.
pub fn OperationType::keyword(self : OperationType) -> String {
  match self {
    Query => "query"
    Mutation => "mutation"
    Subscription => "subscription"
  }
}

///|
/// A string literal: `block` is true for `"""block strings"""`.
#derive(Eq, @debug.Debug)
pub(all) struct StringValueNode {
  value : String
  block : Bool
  loc : Location
}

///|
/// An input value literal (graphql-js `ValueNode`).
#derive(Eq, @debug.Debug)
pub(all) enum ValueNode {
  Variable(NameNode, loc~ : Location)
  Int(String, loc~ : Location)
  Float(String, loc~ : Location)
  String(String, block~ : Bool, loc~ : Location)
  Boolean(Bool, loc~ : Location)
  Null(loc~ : Location)
  Enum(String, loc~ : Location)
  List(Array[ValueNode], loc~ : Location)
  Object(Array[ObjectFieldNode], loc~ : Location)
}

///|
/// The location of a value literal.
pub fn ValueNode::loc(self : ValueNode) -> Location {
  match self {
    Variable(_, loc~)
    | Int(_, loc~)
    | Float(_, loc~)
    | String(_, loc~, ..)
    | Boolean(_, loc~)
    | Null(loc~)
    | Enum(_, loc~)
    | List(_, loc~)
    | Object(_, loc~) => loc
  }
}

///|
/// One `name: value` entry of an object literal.
#derive(Eq, @debug.Debug)
pub(all) struct ObjectFieldNode {
  name : NameNode
  value : ValueNode
  loc : Location
}

///|
/// A type reference: named, list or non-null.
#derive(Eq, @debug.Debug)
pub(all) enum TypeNode {
  Named(NameNode, loc~ : Location)
  List(TypeNode, loc~ : Location)
  NonNull(TypeNode, loc~ : Location)
}

///|
/// The location of a type reference.
pub fn TypeNode::loc(self : TypeNode) -> Location {
  match self {
    Named(_, loc~) | List(_, loc~) | NonNull(_, loc~) => loc
  }
}

///|
/// The innermost named type of a type reference.
pub fn TypeNode::named(self : TypeNode) -> NameNode {
  match self {
    Named(n, ..) => n
    List(t, ..) | NonNull(t, ..) => t.named()
  }
}

///|
/// A `name: value` argument.
#derive(Eq, @debug.Debug)
pub(all) struct ArgumentNode {
  name : NameNode
  value : ValueNode
  loc : Location
}

///|
/// A directive application `@name(args)`.
#derive(Eq, @debug.Debug)
pub(all) struct DirectiveNode {
  name : NameNode
  arguments : Array[ArgumentNode]
  loc : Location
}

///|
/// A field selection.
#derive(Eq, @debug.Debug)
pub(all) struct FieldNode {
  alias_ : NameNode?
  name : NameNode
  arguments : Array[ArgumentNode]
  directives : Array[DirectiveNode]
  selection_set : SelectionSetNode?
  loc : Location
}

///|
/// The response key of a field: its alias, or its name.
pub fn FieldNode::response_key(self : FieldNode) -> String {
  match self.alias_ {
    Some(a) => a.value
    None => self.name.value
  }
}

///|
/// A `...Name` fragment spread.
#derive(Eq, @debug.Debug)
pub(all) struct FragmentSpreadNode {
  name : NameNode
  directives : Array[DirectiveNode]
  loc : Location
}

///|
/// A `... on Type { }` inline fragment.
#derive(Eq, @debug.Debug)
pub(all) struct InlineFragmentNode {
  type_condition : NameNode?
  directives : Array[DirectiveNode]
  selection_set : SelectionSetNode
  loc : Location
}

///|
/// One selection.
#derive(Eq, @debug.Debug)
pub(all) enum SelectionNode {
  Field(FieldNode)
  FragmentSpread(FragmentSpreadNode)
  InlineFragment(InlineFragmentNode)
}

///|
/// The location of a selection.
pub fn SelectionNode::loc(self : SelectionNode) -> Location {
  match self {
    Field(f) => f.loc
    FragmentSpread(f) => f.loc
    InlineFragment(f) => f.loc
  }
}

///|
/// A `{ ... }` selection set.
#derive(Eq, @debug.Debug)
pub(all) struct SelectionSetNode {
  selections : Array[SelectionNode]
  loc : Location
}

///|
/// A `$name: Type = default @directives` variable definition.
#derive(Eq, @debug.Debug)
pub(all) struct VariableDefinitionNode {
  description : StringValueNode?
  variable : NameNode
  variable_loc : Location
  type_ : TypeNode
  default_value : ValueNode?
  directives : Array[DirectiveNode]
  loc : Location
}

///|
/// An operation definition.
#derive(Eq, @debug.Debug)
pub(all) struct OperationDefinitionNode {
  operation : OperationType
  description : StringValueNode?
  name : NameNode?
  variable_definitions : Array[VariableDefinitionNode]
  directives : Array[DirectiveNode]
  selection_set : SelectionSetNode
  loc : Location
}

///|
/// A fragment definition.
#derive(Eq, @debug.Debug)
pub(all) struct FragmentDefinitionNode {
  description : StringValueNode?
  name : NameNode
  type_condition : NameNode
  directives : Array[DirectiveNode]
  selection_set : SelectionSetNode
  loc : Location
}

///|
/// `query: Type` inside a schema definition or extension.
#derive(Eq, @debug.Debug)
pub(all) struct OperationTypeDefinitionNode {
  operation : OperationType
  type_ : NameNode
  loc : Location
}

///|
/// A `schema` definition or `extend schema` extension.
#derive(Eq, @debug.Debug)
pub(all) struct SchemaDefinitionNode {
  extension : Bool
  description : StringValueNode?
  directives : Array[DirectiveNode]
  operation_types : Array[OperationTypeDefinitionNode]
  loc : Location
}

///|
/// An argument or input field definition.
#derive(Eq, @debug.Debug)
pub(all) struct InputValueDefinitionNode {
  description : StringValueNode?
  name : NameNode
  type_ : TypeNode
  default_value : ValueNode?
  directives : Array[DirectiveNode]
  loc : Location
}

///|
/// A field definition of an object or interface type.
#derive(Eq, @debug.Debug)
pub(all) struct FieldDefinitionNode {
  description : StringValueNode?
  name : NameNode
  arguments : Array[InputValueDefinitionNode]
  type_ : TypeNode
  directives : Array[DirectiveNode]
  loc : Location
}

///|
/// An enum value definition.
#derive(Eq, @debug.Debug)
pub(all) struct EnumValueDefinitionNode {
  description : StringValueNode?
  name : NameNode
  directives : Array[DirectiveNode]
  loc : Location
}

///|
/// The kind of a named type definition.
#derive(Eq, @debug.Debug)
pub(all) enum TypeDefinitionKind {
  Scalar
  Object
  Interface
  Union
  Enum
  InputObject
}

///|
/// The SDL keyword of a type definition kind.
pub fn TypeDefinitionKind::keyword(self : TypeDefinitionKind) -> String {
  match self {
    Scalar => "scalar"
    Object => "type"
    Interface => "interface"
    Union => "union"
    Enum => "enum"
    InputObject => "input"
  }
}

///|
/// A named type definition or extension. Only the parts its `kind` allows
/// are non-empty: `interfaces` and `fields` for objects and interfaces,
/// `types` for unions, `values` for enums, `input_fields` for input objects.
#derive(Eq, @debug.Debug)
pub(all) struct TypeDefinitionNode {
  kind : TypeDefinitionKind
  extension : Bool
  description : StringValueNode?
  name : NameNode
  interfaces : Array[NameNode]
  directives : Array[DirectiveNode]
  fields : Array[FieldDefinitionNode]
  types : Array[NameNode]
  values : Array[EnumValueDefinitionNode]
  input_fields : Array[InputValueDefinitionNode]
  loc : Location
}

///|
/// A `directive @name(args) repeatable on LOCATIONS` definition.
#derive(Eq, @debug.Debug)
pub(all) struct DirectiveDefinitionNode {
  description : StringValueNode?
  name : NameNode
  arguments : Array[InputValueDefinitionNode]
  repeatable : Bool
  locations : Array[NameNode]
  loc : Location
}

///|
/// A top-level definition.
#derive(Eq, @debug.Debug)
pub(all) enum DefinitionNode {
  Operation(OperationDefinitionNode)
  Fragment(FragmentDefinitionNode)
  Schema(SchemaDefinitionNode)
  Type(TypeDefinitionNode)
  Directive(DirectiveDefinitionNode)
}

///|
/// The location of a definition.
pub fn DefinitionNode::loc(self : DefinitionNode) -> Location {
  match self {
    Operation(d) => d.loc
    Fragment(d) => d.loc
    Schema(d) => d.loc
    Type(d) => d.loc
    Directive(d) => d.loc
  }
}

///|
/// A parsed document plus the source text it came from (used to compute
/// error line/column locations).
#derive(Eq, @debug.Debug)
pub(all) struct DocumentNode {
  definitions : Array[DefinitionNode]
  source : String
  token_count : Int32
}

///|
/// A 1-based line/column position in a source (graphql-js `SourceLocation`).
#derive(Eq, Hash, @debug.Debug)
pub(all) struct SourceLocation {
  line : Int32
  column : Int32
}

///|
/// The line/column of a UTF-16 offset in `source`, as graphql-js
/// `getLocation` computes it (`\r\n`, `\r` and `\n` each end a line).
pub fn SourceLocation::of(source : String, offset : Int32) -> SourceLocation {
  let mut line = 1
  let mut line_start = 0
  let mut i = 0
  let n = source.length()
  while i < n && i < offset {
    let c = code_unit(source, i)
    if c == 0x0A || c == 0x0D {
      let len = if c == 0x0D && code_unit(source, i + 1) == 0x0A {
        2
      } else {
        1
      }
      line += 1
      line_start = i + len
      i += len
    } else {
      i += 1
    }
  }
  { line, column: offset + 1 - line_start, }
}

///|
/// The UTF-16 code unit at `i`, or -1 past either end.
fn code_unit(s : String, i : Int32) -> Int32 {
  match s.get(i) {
    Some(c) => c.to_int()
    None => -1
  }
}

///|
/// The line/column of a node location's start within this document.
pub fn DocumentNode::location_of(
  self : DocumentNode,
  loc : Location,
) -> SourceLocation {
  SourceLocation::of(self.source, loc.start)
}

///|
/// The operation definitions of a document, in order.
pub fn DocumentNode::operations(
  self : DocumentNode,
) -> Array[OperationDefinitionNode] {
  self.definitions.filter_map(d => {
    if d is Operation(o) {
      Some(o)
    } else {
      None
    }
  })
}

///|
/// The fragment definitions of a document, in order.
pub fn DocumentNode::fragments(
  self : DocumentNode,
) -> Array[FragmentDefinitionNode] {
  self.definitions.filter_map(d => if d is Fragment(f) { Some(f) } else { None })
}
