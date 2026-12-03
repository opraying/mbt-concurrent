/// - **Overlay**: c-procedural — Input value coercion (variables, literals, defaults) and literal printing, following graphql-js `coerceInputValue`, `valueFromAST` and `astFromValue`.

///|
/// graphql-js `suggestionList`: options within a lexical distance of
/// `input`, closest first.
fn suggestion_list(input : String, options : Array[String]) -> Array[String] {
  let threshold = input.length() * 4 / 10 + 1
  let input_lower = input.to_lower()
  let scored : Array[(String, Int32)] = []
  for option in options {
    let d = lexical_distance(input, input_lower, option, threshold)
    if d is Some(d) && !scored.iter().any(s => s.0 == option) {
      scored.push((option, d))
    }
  }
  scored.sort_by((a, b) => {
    let diff = a.1 - b.1
    if diff != 0 {
      diff
    } else {
      natural_compare(a.0, b.0)
    }
  })
  scored.map(s => s.0)
}

///|
fn lexical_distance(
  input : String,
  input_lower : String,
  option : String,
  threshold : Int32,
) -> Int32? {
  if input == option {
    return Some(0)
  }
  let option_lower = option.to_lower()
  if input_lower == option_lower {
    return Some(1)
  }
  let mut a = option_lower
  let mut b = input_lower
  if a.length() < b.length() {
    let t = a
    a = b
    b = t
  }
  let a_len = a.length()
  let b_len = b.length()
  if a_len - b_len > threshold {
    return None
  }
  let rows = [
    Array::make(b_len + 1, 0),
    Array::make(b_len + 1, 0),
    Array::make(b_len + 1, 0),
  ]
  for j in 0..<=b_len {
    rows[0][j] = j
  }
  for i in 1..<=a_len {
    let up = rows[(i - 1) % 3]
    let cur = rows[i % 3]
    cur[0] = i
    let mut smallest = i
    for j in 1..<=b_len {
      let cost = if code_unit(a, i - 1) == code_unit(b, j - 1) { 0 } else { 1 }
      let mut cell = imin(up[j] + 1, imin(cur[j - 1] + 1, up[j - 1] + cost))
      if i > 1 &&
        j > 1 &&
        code_unit(a, i - 1) == code_unit(b, j - 2) &&
        code_unit(a, i - 2) == code_unit(b, j - 1) {
        cell = imin(cell, rows[(i - 2) % 3][j - 2] + 1)
      }
      if cell < smallest {
        smallest = cell
      }
      cur[j] = cell
    }
    if smallest > threshold {
      return None
    }
  }
  let d = rows[a_len % 3][b_len]
  if d <= threshold {
    Some(d)
  } else {
    None
  }
}

///|
fn imin(a : Int32, b : Int32) -> Int32 {
  if a < b {
    a
  } else {
    b
  }
}

///|
/// graphql-js `naturalCompare`.
fn natural_compare(a : String, b : String) -> Int32 {
  let mut ai = 0
  let mut bi = 0
  while ai < a.length() && bi < b.length() {
    let mut ac = code_unit(a, ai)
    let mut bc = code_unit(b, bi)
    if is_digit(ac) && is_digit(bc) {
      let mut an = 0
      while true {
        ai += 1
        an = an * 10 + ac - 48
        ac = code_unit(a, ai)
        if !(is_digit(ac) && an > 0) {
          break
        }
      }
      let mut bn = 0
      while true {
        bi += 1
        bn = bn * 10 + bc - 48
        bc = code_unit(b, bi)
        if !(is_digit(bc) && bn > 0) {
          break
        }
      }
      if an < bn {
        return -1
      }
      if an > bn {
        return 1
      }
    } else {
      if ac < bc {
        return -1
      }
      if ac > bc {
        return 1
      }
      ai += 1
      bi += 1
    }
  }
  a.length() - b.length()
}

///|
/// graphql-js `didYouMean`.
fn did_you_mean(suggestions : Array[String], sub? : String) -> String {
  let mut message = " Did you mean "
  if sub is Some(s) {
    message = message + s + " "
  }
  let quoted = suggestions.map(s => "\"" + s + "\"")
  match quoted.length() {
    0 => ""
    1 => message + quoted[0] + "?"
    2 => message + quoted[0] + " or " + quoted[1] + "?"
    _ => {
      let selected = quoted[0:imin(5, quoted.length())].to_owned()
      let last = selected.pop().unwrap_or("")
      message + selected.join(", ") + ", or " + last + "?"
    }
  }
}

///|
fn did_you_mean_enum_value(e : EnumType, value : String) -> String {
  did_you_mean(
    suggestion_list(value, e.values.map(v => v.name)),
    sub="the enum value",
  )
}

///|
/// A literal converted to a value without a type (graphql-js
/// `valueFromASTUntyped`); variables are looked up in `variables`.
pub fn value_from_ast_untyped(
  node : ValueNode,
  variables : Map[String, Json]?,
) -> Json raise {
  match node {
    Null(..) => Json::null()
    Int(s, ..) | Float(s, ..) =>
      @json.parse(s) catch {
        _ => Json::number(0.0 / 0.0)
      }
    String(s, ..) | Enum(s, ..) => Json::string(s)
    Boolean(b, ..) => Json::boolean(b)
    List(vs, ..) =>
      Json::array(vs.map(v => value_from_ast_untyped(v, variables)))
    Object(fs, ..) => {
      let m : Map[String, Json] = Map([])
      for f in fs {
        m[f.name.value] = value_from_ast_untyped(f.value, variables)
      }
      Json::object(m)
    }
    Variable(n, ..) =>
      match variables {
        Some(vs) => vs.get(n.value).unwrap_or(Json::null())
        None => Json::null()
      }
  }
}

///|
fn GraphQLSchema::leaf_parse_literal(
  self : GraphQLSchema,
  t : NamedType,
  node : ValueNode,
  variables : Map[String, Json]?,
  hide_suggestions~ : Bool = false,
) -> Json raise {
  ignore(self)
  match t {
    Scalar(s) => (s.parse_literal)(node, variables)
    Enum(e) =>
      match node {
        Enum(name, ..) =>
          match e.values.iter().find_first(v => v.name == name) {
            Some(v) => v.value
            None => {
              let s = print_value(node)
              raise gql_error(
                "Value \"\{s}\" does not exist in \"\{e.name}\" enum." +
                (if hide_suggestions {
                  ""
                } else {
                  did_you_mean_enum_value(e, s)
                }),
              )
            }
          }
        _ => {
          let s = print_value(node)
          raise gql_error(
            "Enum \"\{e.name}\" cannot represent non-enum value: \{s}." +
            (if hide_suggestions { "" } else { did_you_mean_enum_value(e, s) }),
          )
        }
      }
    _ => raise gql_error("Unexpected input type: " + t.name())
  }
}

///|
fn leaf_parse_value(
  t : NamedType,
  v : Json,
  hide_suggestions : Bool,
) -> Json raise {
  match t {
    Scalar(s) => (s.parse_value)(v)
    Enum(e) =>
      match v {
        String(name) =>
          match e.values.iter().find_first(x => x.name == name) {
            Some(x) => x.value
            None =>
              raise gql_error(
                "Value \"\{name}\" does not exist in \"\{e.name}\" enum." +
                (if hide_suggestions {
                  ""
                } else {
                  did_you_mean_enum_value(e, name)
                }),
              )
          }
        _ => {
          let s = js_inspect(v)
          raise gql_error(
            "Enum \"\{e.name}\" cannot represent non-string value: \{s}." +
            (if hide_suggestions { "" } else { did_you_mean_enum_value(e, s) }),
          )
        }
      }
    _ => raise gql_error("Unexpected input type: " + t.name())
  }
}

///|
/// Serialize a resolved leaf value (scalar `serialize`, or enum internal
/// value to its name).
fn leaf_serialize(t : NamedType, v : Json) -> Json raise {
  match t {
    Scalar(s) => (s.serialize)(v)
    Enum(e) =>
      match e.values.iter().find_first(x => x.value == v) {
        Some(x) => Json::string(x.name)
        None =>
          raise gql_error(
            "Enum \"\{e.name}\" cannot represent value: \{js_inspect(v)}",
          )
      }
    _ => raise gql_error("Unexpected leaf type: " + t.name())
  }
}

///|
fn is_missing_variable(
  node : ValueNode,
  variables : Map[String, Json]?,
) -> Bool {
  match node {
    Variable(n, ..) =>
      match variables {
        Some(vs) => !vs.contains(n.value)
        None => true
      }
    _ => false
  }
}

///|
/// Convert a literal to an internal value of `type_` (graphql-js
/// `valueFromAST`). `None` means the literal is invalid for the type.
pub fn GraphQLSchema::value_from_ast(
  self : GraphQLSchema,
  node : ValueNode,
  type_ : TypeRef,
  variables? : Map[String, Json],
) -> Json? {
  if node is Variable(n, ..) {
    guard variables is Some(vs) && vs.get(n.value) is Some(v) else {
      return None
    }
    if v is Null && type_.is_non_null() {
      return None
    }
    return Some(v)
  }
  match type_ {
    NonNull(inner) =>
      if node is Null(..) {
        None
      } else {
        self.value_from_ast(node, inner, variables?)
      }
    _ if node is Null(..) => Some(Json::null())
    List(item) =>
      match node {
        List(vs, ..) => {
          let out = []
          for v in vs {
            if is_missing_variable(v, variables) {
              if item.is_non_null() {
                return None
              }
              out.push(Json::null())
            } else {
              match self.value_from_ast(v, item, variables?) {
                Some(x) => out.push(x)
                None => return None
              }
            }
          }
          Some(Json::array(out))
        }
        _ =>
          match self.value_from_ast(node, item, variables?) {
            Some(x) => Some(Json::array([x]))
            None => None
          }
      }
    Named(name) =>
      match self.types.get(name) {
        Some(InputObject(io)) => {
          guard node is Object(fields, ..) else { return None }
          let out : Map[String, Json] = Map([])
          for f in io.fields {
            let fnode = fields.iter().find_first(x => x.name.value == f.name)
            match fnode {
              Some(fnode) if !is_missing_variable(fnode.value, variables) =>
                match self.value_from_ast(fnode.value, f.type_, variables?) {
                  Some(x) => out[f.name] = x
                  None => return None
                }
              _ =>
                match f.default_value {
                  Some(d) => out[f.name] = d
                  None => if f.type_.is_non_null() { return None }
                }
            }
          }
          if io.is_one_of {
            if out.length() != 1 {
              return None
            }
            for _, v in out {
              if v is Null {
                return None
              }
            }
          }
          Some(Json::object(out))
        }
        Some(t) if t.is_leaf() =>
          Some(self.leaf_parse_literal(t, node, variables)) catch {
            _ => None
          }
        _ => None
      }
  }
}

///|
fn print_path_array(path : Array[PathSegment]) -> String {
  let sb = StringBuilder()
  for p in path {
    match p {
      Key(k) => {
        sb.write_char('.')
        sb.write_string(k)
      }
      Index(i) => sb.write_string("[\{i}]")
    }
  }
  sb.to_string()
}

///|
/// Coerce an external input value (a variable value) to `type_` (graphql-js
/// `coerceInputValue`). Every problem is reported through `on_error` with
/// the path inside the value, the offending value and the error.
pub fn GraphQLSchema::coerce_input_value(
  self : GraphQLSchema,
  value : Json?,
  type_ : TypeRef,
  on_error : (Array[PathSegment], Json, GraphQLError) -> Unit,
  hide_suggestions~ : Bool = false,
) -> Json? {
  self.coerce_impl(value, type_, on_error, [], hide_suggestions)
}

///|
fn GraphQLSchema::coerce_impl(
  self : GraphQLSchema,
  value : Json?,
  type_ : TypeRef,
  on_error : (Array[PathSegment], Json, GraphQLError) -> Unit,
  path : Array[PathSegment],
  hide : Bool,
) -> Json? {
  match type_ {
    NonNull(inner) => {
      if value is Some(v) && !(v is Null) {
        return self.coerce_impl(value, inner, on_error, path, hide)
      }
      on_error(
        path,
        value.unwrap_or(Json::null()),
        GraphQLError::make(
          "Expected non-nullable type \"\{type_}\" not to be null.",
        ),
      )
      return None
    }
    _ => ()
  }
  guard value is Some(v) && !(v is Null) else { return Some(Json::null()) }
  match type_ {
    NonNull(_) => None
    List(item) =>
      match v {
        Array(xs) => {
          let out = []
          for i, x in xs {
            let p = path.copy()
            p.push(Index(i))
            out.push(
              self
              .coerce_impl(Some(x), item, on_error, p, hide)
              .unwrap_or(Json::null()),
            )
          }
          Some(Json::array(out))
        }
        _ =>
          match self.coerce_impl(Some(v), item, on_error, path, hide) {
            Some(x) => Some(Json::array([x]))
            None => Some(Json::array([Json::null()]))
          }
      }
    Named(name) =>
      match self.types.get(name) {
        Some(InputObject(io)) => {
          guard v is Object(m) else {
            on_error(
              path,
              v,
              GraphQLError::make(
                "Expected type \"\{io.name}\" to be an object.",
              ),
            )
            return None
          }
          let out : Map[String, Json] = Map([])
          for f in io.fields {
            match m.get(f.name) {
              None => {
                if f.default_value is Some(d) {
                  out[f.name] = d
                } else if f.type_.is_non_null() {
                  on_error(
                    path,
                    v,
                    GraphQLError::make(
                      "Field \"\{f.name}\" of required type \"\{f.type_}\" was not provided.",
                    ),
                  )
                }
                continue
              }
              Some(fv) => {
                let p = path.copy()
                p.push(Key(f.name))
                match self.coerce_impl(Some(fv), f.type_, on_error, p, hide) {
                  Some(x) => out[f.name] = x
                  None => ()
                }
              }
            }
          }
          for k, _ in m {
            if !io.fields.iter().any(f => f.name == k) {
              let suggestions = if hide {
                []
              } else {
                suggestion_list(k, io.fields.map(f => f.name))
              }
              on_error(
                path,
                v,
                GraphQLError::make(
                  "Field \"\{k}\" is not defined by type \"\{io.name}\"." +
                  did_you_mean(suggestions),
                ),
              )
            }
          }
          if io.is_one_of {
            if out.length() != 1 {
              on_error(
                path,
                v,
                GraphQLError::make(
                  "Exactly one key must be specified for OneOf type \"\{io.name}\".",
                ),
              )
            }
            for k, x in out {
              if x is Null {
                let p = path.copy()
                p.push(Key(k))
                on_error(
                  p,
                  x,
                  GraphQLError::make("Field \"\{k}\" must be non-null."),
                )
              }
              break
            }
          }
          Some(Json::object(out))
        }
        Some(t) if t.is_leaf() =>
          Some(leaf_parse_value(t, v, hide)) catch {
            GraphQLException(e) => {
              on_error(path, v, e)
              None
            }
            err => {
              on_error(
                path,
                v,
                GraphQLError::make(
                  "Expected type \"\{name}\". " + error_message(err),
                ),
              )
              None
            }
          }
        _ => None
      }
  }
}

///|
/// The message of an arbitrary error raised by user code.
fn error_message(err : Error) -> String {
  match err {
    GraphQLException(e) => e.message
    Failure(m) => m
    _ => "\{err}"
  }
}

///|
let integer_string_re : (String) -> Bool = s => {
  let n = s.length()
  if n == 0 {
    return false
  }
  let mut i = 0
  if code_unit(s, 0) == 0x2D {
    i = 1
  }
  if i >= n {
    return false
  }
  if code_unit(s, i) == 0x30 {
    return i + 1 == n
  }
  for j in i..<n {
    if !is_digit(code_unit(s, j)) {
      return false
    }
  }
  true
}

///|
let no_loc : Location = { start: 0, end_: 0, }

///|
/// The literal for an internal value of `type_` (graphql-js
/// `astFromValue`), used to print default values. `None` when the value
/// cannot be represented.
pub fn GraphQLSchema::ast_from_value(
  self : GraphQLSchema,
  value : Json,
  type_ : TypeRef,
) -> ValueNode? raise {
  match type_ {
    NonNull(inner) =>
      match self.ast_from_value(value, inner) {
        Some(Null(..)) => None
        x => x
      }
    _ if value is Null => Some(Null(loc=no_loc))
    List(item) =>
      match value {
        Array(xs) => {
          let out = []
          for x in xs {
            if self.ast_from_value(x, item) is Some(n) {
              out.push(n)
            }
          }
          Some(List(out, loc=no_loc))
        }
        _ => self.ast_from_value(value, item)
      }
    Named(name) =>
      match self.types.get(name) {
        Some(InputObject(io)) => {
          guard value is Object(m) else { return None }
          let fields = []
          for f in io.fields {
            guard m.get(f.name) is Some(fv) else { continue }
            if self.ast_from_value(fv, f.type_) is Some(n) {
              fields.push(ObjectFieldNode::{
                name: { value: f.name, loc: no_loc, },
                value: n,
                loc: no_loc,
              })
            }
          }
          Some(Object(fields, loc=no_loc))
        }
        Some(t) if t.is_leaf() => {
          let serialized = leaf_serialize(t, value)
          match serialized {
            Null => None
            True => Some(Boolean(true, loc=no_loc))
            False => Some(Boolean(false, loc=no_loc))
            Number(n, ..) if is_finite(n) => {
              let s = js_number(n)
              Some(
                if integer_string_re(s) {
                  ValueNode::Int(s, loc=no_loc)
                } else {
                  ValueNode::Float(s, loc=no_loc)
                },
              )
            }
            String(s) =>
              if t is Enum(_) {
                Some(Enum(s, loc=no_loc))
              } else if name == "ID" && integer_string_re(s) {
                Some(Int(s, loc=no_loc))
              } else {
                Some(String(s, block=false, loc=no_loc))
              }
            _ =>
              raise Failure(
                "Cannot convert value to AST: \{js_inspect(serialized)}.",
              )
          }
        }
        _ => None
      }
  }
}
