/// - **Overlay**: sum-view — `Issue` error tree, `SchemaError`, and tree / flat / Effect-default formatters.

///|
/// One step of the path from the root input to the place where an `Issue` occurred.
#derive(Eq, @debug.Debug)
pub(all) enum PathSegment {
  Key(String)
  Index(Int32)
}

///|
/// Structured, accumulated description of why decoding, encoding or validation failed
/// (Effect `SchemaIssue.Issue`). `actual` holds the offending input as `Json` when it is known.
#derive(Eq)
pub(all) enum Issue {
  /// The input has the wrong runtime type.
  InvalidType(expected~ : String, actual~ : Json?)
  /// The input has the right type but an invalid value; an empty `message` selects the default text.
  InvalidValue(actual~ : Json?, message~ : String)
  /// A required key or tuple element is absent.
  MissingKey
  /// A key that the schema does not declare (only with `on_excess_property=Error`).
  UnexpectedKey(actual~ : Json)
  /// The operation is not allowed (for example encoding a `Redacted`).
  Forbidden(message~ : String)
  /// A check (refinement) named by `expected` rejected the value.
  Filter(actual~ : Json?, expected~ : String, issue~ : Issue)
  /// A transformation failed.
  Encoding(actual~ : Json?, issue~ : Issue)
  /// `issue` occurred at `path` below the current value.
  Pointer(path~ : Array[PathSegment], issue~ : Issue)
  /// Several issues of one composite value (struct, array, tuple, record, check group).
  Composite(expected~ : String, actual~ : Json?, issues~ : Array[Issue])
  /// No member of a union matched; `issues` is empty when no member was even a candidate.
  AnyOf(expected~ : String, actual~ : Json?, issues~ : Array[Issue])
  /// More than one member of a `OneOf` union matched.
  OneOf(expected~ : String, actual~ : Json?, successes~ : Array[String])
}

///|
/// One leaf of an `Issue` tree: the full path from the root and the rendered message.
#derive(Eq, @debug.Debug)
pub(all) struct FlatIssue {
  path : Array[PathSegment]
  message : String
}

///|
/// Error raised by the raising `Schema` entry points; carries the full `Issue` tree.
#derive(Eq)
pub(all) suberror SchemaError {
  SchemaError(Issue)
}

///|
/// Return the `Issue` tree carried by this error.
pub fn SchemaError::issue(self : SchemaError) -> Issue {
  let SchemaError(issue) = self
  issue
}

///|
pub impl Show for SchemaError with fn output(self, logger) {
  logger.write_string(self.issue().format())
}

///|
pub extend SchemaError with Show::{output}

///|
pub impl Show for Issue with fn output(self, logger) {
  logger.write_string(self.format())
}

///|
pub extend Issue with Show::{output}

///|
pub impl @debug.Debug for Issue with fn to_repr(self) {
  @debug.Repr::string(self.format())
}

///|
pub impl @debug.Debug for SchemaError with fn to_repr(self) {
  @debug.Repr::string(self.issue().format())
}

///|
fn show_actual(actual : Json?) -> String? {
  match actual {
    Some(j) => Some(j.stringify())
    None => None
  }
}

///|
fn expected_message(
  expected : String,
  actual : Json?,
  report_input~ : Bool = true,
) -> String {
  match show_actual(if report_input { actual } else { None }) {
    Some(a) => "Expected \{expected}, got \{a}"
    None => "Expected \{expected}"
  }
}

///|
fn is_plain_key(key : String) -> Bool {
  if key.length() == 0 {
    return false
  }
  for i, c in key {
    let ok = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      c == '_' ||
      c == '$' ||
      (i > 0 && c >= '0' && c <= '9')
    if !ok {
      return false
    }
  }
  true
}

///|
/// Render a path in Effect's bracket form, e.g. `["user"]["tags"][0]`.
pub fn PathSegment::format_path(path : ArrayView[PathSegment]) -> String {
  let sb = StringBuilder()
  for seg in path {
    match seg {
      Key(k) => {
        sb.write_string("[")
        sb.write_string(Json::string(k).stringify())
        sb.write_string("]")
      }
      Index(i) => sb.write_string("[\{i}]")
    }
  }
  sb.to_string()
}

///|
/// Render a path in dotted form, e.g. `user.tags[0]` (keys that are not identifiers are bracketed).
pub fn PathSegment::format_dotted(path : ArrayView[PathSegment]) -> String {
  let sb = StringBuilder()
  for i, seg in path {
    match seg {
      Key(k) =>
        if is_plain_key(k) {
          if i > 0 {
            sb.write_string(".")
          }
          sb.write_string(k)
        } else {
          sb.write_string("[")
          sb.write_string(Json::string(k).stringify())
          sb.write_string("]")
        }
      Index(i) => sb.write_string("[\{i}]")
    }
  }
  sb.to_string()
}

///|
fn leaf_message(issue : Issue, report_input~ : Bool = true) -> String {
  match issue {
    InvalidType(expected~, actual~) =>
      expected_message(expected, actual, report_input~)
    InvalidValue(actual~, message~) =>
      if message != "" {
        message
      } else {
        match show_actual(if report_input { actual } else { None }) {
          Some(a) => "Invalid data \{a}"
          None => "Expected a valid value"
        }
      }
    MissingKey => "Missing key"
    UnexpectedKey(actual~) =>
      if report_input {
        "Unexpected key with value \{actual.stringify()}"
      } else {
        "Expected no excess property"
      }
    Forbidden(message~) =>
      if message != "" {
        message
      } else {
        "Forbidden operation"
      }
    OneOf(actual~, ..) =>
      match show_actual(if report_input { actual } else { None }) {
        Some(a) => "Expected exactly one member to match the input \{a}"
        None => "Expected exactly one member to match"
      }
    AnyOf(expected~, actual~, ..) =>
      expected_message(expected, actual, report_input~)
    Composite(expected~, actual~, ..) =>
      expected_message(expected, actual, report_input~)
    Filter(expected~, actual~, ..) =>
      expected_message(expected, actual, report_input~)
    Encoding(issue~, ..) => leaf_message(issue, report_input~)
    Pointer(issue~, ..) => leaf_message(issue, report_input~)
  }
}

///|
fn filter_message(
  expected : String,
  actual : Json?,
  inner : Issue,
  report_input~ : Bool = true,
) -> String? {
  match inner {
    InvalidValue(message="", ..) =>
      Some(expected_message(expected, actual, report_input~))
    InvalidValue(message~, ..) => Some(message)
    _ => None
  }
}

///|
fn flatten_into(
  issue : Issue,
  path : Array[PathSegment],
  message : String?,
  out : Array[FlatIssue],
  report_input~ : Bool = true,
) -> Unit {
  match issue {
    Filter(actual~, expected~, issue=inner) => {
      let m = match message {
        Some(_) => message
        None => filter_message(expected, actual, inner, report_input~)
      }
      flatten_into(inner, path, m, out, report_input~)
    }
    Encoding(issue=inner, ..) =>
      flatten_into(inner, path, message, out, report_input~)
    Pointer(path=p, issue=inner) => {
      let next = path.copy()
      for seg in p {
        next.push(seg)
      }
      flatten_into(inner, next, message, out, report_input~)
    }
    Composite(issues~, ..) | AnyOf(issues~, ..) if issues.length() > 0 => {
      // Do not let an outer `Filter` message clobber distinct multi-error leaves.
      let child_msg = if issues.length() > 1 { None } else { message }
      for child in issues {
        flatten_into(child, path, child_msg, out, report_input~)
      }
    }
    _ =>
      out.push({
        path,
        message: match message {
          Some(m) => m
          None => leaf_message(issue, report_input~)
        },
      })
  }
}

///|
/// Flatten the tree into its leaves, each with its absolute path and message
/// (the shape Effect's Standard Schema formatter produces).
pub fn Issue::flatten(self : Issue) -> Array[FlatIssue] {
  let out = []
  flatten_into(self, [], None, out)
  out
}

///|
/// Effect's default formatter: one `message` per leaf, followed by `  at ["path"][0]` when the
/// leaf is not at the root; leaves are separated by newlines.
///
/// With `report_input=true` (the default) messages include the offending input our issues
/// always record, as Effect does when decoding with `reportInput: true`
/// (`Expected string, got null`). With `report_input=false` the input is left out, matching
/// Effect's default (`reportInput` unset): `Expected string`, `Expected no excess property`
/// for an unexpected key, and `Expected a valid value` for an `InvalidValue` without a message.
pub fn Issue::format(self : Issue, report_input~ : Bool = true) -> String {
  let sb = StringBuilder()
  let leaves = if report_input {
    self.flatten()
  } else {
    let out = []
    flatten_into(self, [], None, out, report_input=false)
    out
  }
  for i, leaf in leaves {
    if i > 0 {
      sb.write_string("\n")
    }
    sb.write_string(leaf.message)
    if leaf.path.length() > 0 {
      sb.write_string("\n  at ")
      sb.write_string(PathSegment::format_path(leaf.path))
    }
  }
  sb.to_string()
}

///|
/// Flat form: one `path: message` line per leaf (dotted paths; a root leaf is just `message`).
pub fn Issue::format_flat(self : Issue) -> String {
  let sb = StringBuilder()
  for i, leaf in self.flatten() {
    if i > 0 {
      sb.write_string("\n")
    }
    if leaf.path.length() > 0 {
      sb.write_string(PathSegment::format_dotted(leaf.path))
      sb.write_string(": ")
    }
    sb.write_string(leaf.message)
  }
  sb.to_string()
}

///|
priv struct TreeNode {
  label : String
  children : Array[TreeNode]
}

///|
fn to_tree(issue : Issue) -> TreeNode {
  match issue {
    Pointer(path~, issue=inner) =>
      { label: PathSegment::format_path(path), children: [to_tree(inner)], }
    Composite(expected~, issues~, ..) | AnyOf(expected~, issues~, ..) if issues.length() >
      0 => { label: expected, children: issues.map(to_tree), }
    Filter(actual~, expected~, issue=inner) =>
      match filter_message(expected, actual, inner) {
        Some(m) => { label: m, children: [], }
        None => { label: expected, children: [to_tree(inner)], }
      }
    Encoding(issue=inner, ..) => to_tree(inner)
    _ => { label: leaf_message(issue), children: [], }
  }
}

///|
fn render_tree(node : TreeNode, prefix : String, sb : StringBuilder) -> Unit {
  for i, child in node.children {
    let last = i == node.children.length() - 1
    sb.write_string("\n")
    sb.write_string(prefix)
    sb.write_string(if last { "└─ " } else { "├─ " })
    sb.write_string(child.label)
    render_tree(child, prefix + (if last { "   " } else { "│  " }), sb)
  }
}

///|
/// Tree form: composite values and paths become branches drawn with `├─` / `└─`.
pub fn Issue::format_tree(self : Issue) -> String {
  let root = to_tree(self)
  let sb = StringBuilder()
  sb.write_string(root.label)
  render_tree(root, "", sb)
  sb.to_string()
}

///|
/// The offending input recorded on this issue, when there is one (Effect `hasInput`).
pub fn Issue::actual(self : Issue) -> Json? {
  match self {
    InvalidType(actual~, ..) => actual
    InvalidValue(actual~, ..) => actual
    UnexpectedKey(actual~) => Some(actual)
    Filter(actual~, ..) => actual
    Encoding(actual~, ..) => actual
    Composite(actual~, ..) => actual
    AnyOf(actual~, ..) => actual
    OneOf(actual~, ..) => actual
    MissingKey | Forbidden(..) | Pointer(..) => None
  }
}

///|
/// Return `true` when this issue records an offending input value (Effect `SchemaIssue.hasInput`).
pub fn Issue::has_input(self : Issue) -> Bool {
  self.actual() is Some(_)
}

///|
/// Wrap this issue so that it is reported at `path` below the current value
/// (nested pointers are merged).
pub fn Issue::at(self : Issue, path : ArrayView[PathSegment]) -> Issue {
  if path.length() == 0 {
    return self
  }
  match self {
    Pointer(path=inner, issue~) => {
      let merged = path.to_owned()
      for seg in inner {
        merged.push(seg)
      }
      Pointer(path=merged, issue~)
    }
    _ => Pointer(path=path.to_owned(), issue=self)
  }
}

///|
/// Return Effect's default `Issue` formatter function `(Issue) -> String`
/// (Effect `SchemaIssue.defaultFormatter`).
pub fn Issue::default_formatter() -> (Issue) -> String {
  Issue::make_formatter_default()
}

///|
/// Construct a customizable `Issue` formatter function `(Issue) -> String` using optional
/// `leaf_hook` and `check_hook` overrides (Effect `SchemaIssue.makeFormatterDefault`).
pub fn Issue::make_formatter_default(
  leaf_hook? : (Issue) -> String,
  check_hook? : (Issue) -> String?,
) -> (Issue) -> String {
  let lh = leaf_hook.unwrap_or(Issue::default_leaf_hook)
  let ch = check_hook.unwrap_or(Issue::default_check_hook)
  issue => issue.format_with_hooks(leaf_hook=lh, check_hook=ch)
}
