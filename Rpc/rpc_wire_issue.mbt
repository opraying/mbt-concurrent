/// - **Overlay**: wire-text — the text Effect's RpcServer puts on the wire for payload decode
///   failures, response encode failures and fatal handler defects.

///|
/// `Defect.location` marking a defect whose wire form is its bare message: Effect
/// dies with a string for payload and response encode failures, where a handler
/// defect encodes as an `Error` (`{"name":"Error","message":...}`).
let wire_string_defect_location : String = "@opraying/concurrent/Rpc#string-defect"

///|
/// Path of the success value inside Effect's encoded `Exit`.
let wire_success_path : Array[@Schema.PathSegment] = [Key("value")]

///|
/// Path of the failure inside Effect's encoded `Exit`, as Effect's encode
/// issue reports it (the cause's internal `reasons` array included).
let wire_failure_path : Array[@Schema.PathSegment] = [
  Key("cause"),
  Key("reasons"),
  Index(0),
  Key("error"),
]

///|
/// The issue as Effect's RpcServer sees it: decoded with the JSON codec
/// (`Schema.toCodecJson`) and without `reportInput`, so no leaf carries the
/// input, and a number leaf names the JSON codec's non-finite strings.
fn resolve_schema_ref(root : Json, node : Json) -> Json {
  match node {
    { "$ref": String(ref_str), .. } =>
      if ref_str.strip_prefix("#/$defs/") is Some(name_view) {
        let name = name_view.to_owned()
        match root {
          { "$defs": Object(defs), .. } =>
            match defs.get(name) {
              Some(target) => target
              None => node
            }
          _ => node
        }
      } else {
        node
      }
    _ => node
  }
}

///|
fn schema_step(root : Json, node : Json, seg : @Schema.PathSegment) -> Json? {
  let cur = resolve_schema_ref(root, node)
  match seg {
    Key(k) =>
      match cur {
        { "properties": Object(props), .. } =>
          match props.get(k) {
            Some(v) => Some(v)
            None =>
              match cur {
                { "additionalProperties": Object(_) as ap, .. } => Some(ap)
                _ => None
              }
          }
        { "additionalProperties": Object(_) as ap, .. } => Some(ap)
        { "anyOf": Array(branches), .. } | { "oneOf": Array(branches), .. } => {
          for b in branches {
            if schema_step(root, b, seg) is Some(found) {
              return Some(found)
            }
          }
          None
        }
        _ => None
      }
    Index(i) =>
      match cur {
        { "prefixItems": Array(items), .. } =>
          if i >= 0 && i < items.length() {
            Some(items[i])
          } else {
            match cur {
              { "items": Object(_) as rest, .. } => Some(rest)
              _ => None
            }
          }
        { "items": Array(items), .. } =>
          if i >= 0 && i < items.length() {
            Some(items[i])
          } else {
            None
          }
        { "items": Object(_) as item_s, .. } => Some(item_s)
        { "anyOf": Array(branches), .. } | { "oneOf": Array(branches), .. } => {
          for b in branches {
            if schema_step(root, b, seg) is Some(found) {
              return Some(found)
            }
          }
          None
        }
        _ => None
      }
  }
}

///|
fn leaf_accepts_non_finite(root : Json, node : Json) -> Bool {
  let cur = resolve_schema_ref(root, node)
  match cur {
    { "type": String("integer"), .. } => false
    { "type": String("number"), .. } => true
    { "anyOf": Array(branches), .. } | { "oneOf": Array(branches), .. } => {
      let mut saw_int = false
      for b in branches {
        let rb = resolve_schema_ref(root, b)
        match rb {
          { "type": String("number"), .. } => return true
          { "type": String("integer"), .. } => saw_int = true
          _ => ()
        }
      }
      !saw_int
    }
    _ => true
  }
}

///|
fn schema_accepts_non_finite(
  root : Json,
  path : Array[@Schema.PathSegment],
) -> Bool {
  let mut cur = root
  for seg in path {
    match schema_step(root, cur, seg) {
      Some(next) => cur = next
      None => return true
    }
  }
  leaf_accepts_non_finite(root, cur)
}

///|
fn wire_issue(
  issue : @Schema.Issue,
  rewrite_number~ : Bool = true,
) -> @Schema.Issue {
  match issue {
    InvalidType(expected="number", actual=Some(String(_))) if rewrite_number =>
      InvalidType(
        expected="\"Infinity\" | \"-Infinity\" | \"NaN\"",
        actual=None,
      )
    InvalidType(expected="number", actual=Some(_)) if rewrite_number =>
      InvalidType(
        expected="number | \"Infinity\" | \"-Infinity\" | \"NaN\"",
        actual=None,
      )
    InvalidType(expected~, ..) => InvalidType(expected~, actual=None)
    InvalidValue(message~, ..) => InvalidValue(actual=None, message~)
    UnexpectedKey(_) =>
      InvalidValue(actual=None, message="Expected no excess property")
    MissingKey => MissingKey
    Forbidden(message~) => Forbidden(message~)
    Filter(expected~, issue~, ..) =>
      Filter(actual=None, expected~, issue=wire_issue(issue, rewrite_number~))
    Encoding(issue~, ..) =>
      Encoding(actual=None, issue=wire_issue(issue, rewrite_number~))
    Pointer(path~, issue~) =>
      Pointer(path~, issue=wire_issue(issue, rewrite_number~))
    Composite(expected~, issues~, ..) =>
      Composite(
        expected~,
        actual=None,
        issues=issues.map(i => wire_issue(i, rewrite_number~)),
      )
    AnyOf(expected~, issues~, ..) =>
      AnyOf(
        expected~,
        actual=None,
        issues=issues.map(i => wire_issue(i, rewrite_number~)),
      )
    OneOf(expected~, successes~, ..) =>
      OneOf(expected~, actual=None, successes~)
  }
}

///|
fn wire_issue_message(
  issue : @Schema.Issue,
  prefix : Array[@Schema.PathSegment],
  schema? : Json,
) -> String {
  let rewrite_number = match schema {
    Some(root) =>
      match issue.flatten().get(0) {
        Some(first) => schema_accepts_non_finite(root, first.path)
        None => true
      }
    None => true
  }
  let leaves = wire_issue(issue, rewrite_number~).at(prefix).flatten()
  guard leaves.get(0) is Some(first) else {
    return wire_issue(issue, rewrite_number~).format()
  }
  let leaf : @Schema.Issue = InvalidValue(actual=None, message=first.message)
  leaf.at(first.path).format()
}

///|
/// The defect Effect's RpcServer answers with when a response does not encode.
fn wire_encode_defect(
  tag : String,
  issue : @Schema.Issue,
  path : Array[@Schema.PathSegment],
) -> @Concurrent.Defect {
  {
    message: "Failed to encode response for RPC \"\{tag}\": \{wire_issue_message(issue, path)}",
    location: wire_string_defect_location,
  }
}

///|
/// The connection-level `Defect` Effect's RpcServer sends instead of an `Exit`
/// when a handler dies (unless `disable_fatal_defects`): the cause has a
/// defect and no interruption. Encode failures are not fatal.
fn RpcServer::fatal_defect(
  self : RpcServer,
  cause : @Concurrent.Cause[Json],
  defect_schema : @Schema.Schema[@Concurrent.Defect]?,
) -> Json? {
  if self.disable_fatal_defects {
    return None
  }
  let mut first : @Concurrent.Defect? = None
  for r in cause.reasons {
    match r {
      Interrupt(_) => return None
      Die(d) if first is None && d.location != wire_string_defect_location =>
        first = Some(d)
      _ => ()
    }
  }
  first.map(d => encode_defect_json(d, defect_schema))
}
