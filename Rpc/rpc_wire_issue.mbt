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
fn wire_issue(issue : @Schema.Issue) -> @Schema.Issue {
  match issue {
    InvalidType(expected="number", actual=Some(String(_))) =>
      InvalidType(
        expected="\"Infinity\" | \"-Infinity\" | \"NaN\"",
        actual=None,
      )
    InvalidType(expected="number", actual=Some(_)) =>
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
      Filter(actual=None, expected~, issue=wire_issue(issue))
    Encoding(issue~, ..) => Encoding(actual=None, issue=wire_issue(issue))
    Pointer(path~, issue~) => Pointer(path~, issue=wire_issue(issue))
    Composite(expected~, issues~, ..) =>
      Composite(expected~, actual=None, issues=issues.map(wire_issue))
    AnyOf(expected~, issues~, ..) =>
      AnyOf(expected~, actual=None, issues=issues.map(wire_issue))
    OneOf(expected~, successes~, ..) =>
      OneOf(expected~, actual=None, successes~)
  }
}

///|
/// Effect's `SchemaIssue.defaultFormatter` text of the first issue (Effect
/// parses with `errors: "first"`), reported below `prefix`.
fn wire_issue_message(
  issue : @Schema.Issue,
  prefix : Array[@Schema.PathSegment],
) -> String {
  let leaves = wire_issue(issue).at(prefix).flatten()
  guard leaves.get(0) is Some(first) else { return wire_issue(issue).format() }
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
