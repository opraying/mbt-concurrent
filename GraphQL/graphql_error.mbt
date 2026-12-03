/// - **Overlay**: sum-view — Spec-shaped GraphQL errors (message, locations, path, extensions) shared by the server and the client.

///|
/// One segment of a response path: an object key or a list index.
#derive(Eq, Hash, @debug.Debug)
pub(all) enum PathSegment {
  Key(String)
  Index(Int32)
}

///|
/// The JSON form of a path segment.
pub fn PathSegment::to_json(self : PathSegment) -> Json {
  match self {
    Key(k) => Json::string(k)
    Index(i) => Json::number(i.to_double())
  }
}

///|
/// A GraphQL error as the spec's response format describes it (graphql-js
/// `GraphQLError`, Effect `GraphQLClientError.GraphQLError`). `extra` keeps
/// any other top-level keys a server sent, as Effect's schema does.
#derive(Eq, @debug.Debug)
pub(all) struct GraphQLError {
  message : String
  locations : Array[SourceLocation]
  path : Array[PathSegment]?
  extensions : Map[String, Json]?
  extra : Map[String, Json]
}

///|
/// Build an error. Empty `locations` are omitted from the JSON form.
pub fn GraphQLError::make(
  message : String,
  locations~ : ArrayView[SourceLocation] = [],
  path? : ArrayView[PathSegment],
  extensions? : Map[String, Json],
) -> GraphQLError {
  {
    message,
    locations: locations.to_owned(),
    path: path.map(p => p.to_owned()),
    extensions,
    extra: Map([]),
  }
}

///|
/// The spec JSON form: `message`, then `locations` (when non-empty),
/// `path` and `extensions` (when set), in graphql-js `toJSON` order.
pub fn GraphQLError::to_json(self : GraphQLError) -> Json {
  let out : Map[String, Json] = { "message": Json::string(self.message) }
  if self.locations.length() > 0 {
    out["locations"] = Json::array(
      self.locations.map(l => {
        let m : Map[String, Json] = {
          "line": Json::number(l.line.to_double()),
          "column": Json::number(l.column.to_double()),
        }
        Json::object(m)
      }),
    )
  }
  if self.path is Some(p) {
    out["path"] = Json::array(p.map(s => s.to_json()))
  }
  if self.extensions is Some(e) && e.length() > 0 {
    out["extensions"] = Json::object(e)
  }
  for k, v in self.extra {
    if !out.contains(k) {
      out[k] = v
    }
  }
  Json::object(out)
}

///|
/// Decode the spec JSON form leniently, as Effect's `GraphQLError` schema
/// does: `message` must be a string; `locations`, `path` and `extensions`
/// must be well formed when present; other keys are kept in `extra`.
pub fn GraphQLError::from_json(json : Json) -> GraphQLError? {
  guard json is Object(m) && m.get("message") is Some(String(message)) else {
    return None
  }
  let locations : Array[SourceLocation] = []
  match m.get("locations") {
    None => ()
    Some(Array(ls)) =>
      for l in ls {
        guard l is Object(lm) &&
          lm.get("line") is Some(Number(line, ..)) &&
          lm.get("column") is Some(Number(column, ..)) else {
          return None
        }
        locations.push({ line: line.to_int(), column: column.to_int(), })
      }
    Some(_) => return None
  }
  let path = match m.get("path") {
    None => None
    Some(Array(ps)) => {
      let out : Array[PathSegment] = []
      for p in ps {
        match p {
          String(s) => out.push(Key(s))
          Number(n, ..) => out.push(Index(n.to_int()))
          _ => return None
        }
      }
      Some(out)
    }
    Some(_) => return None
  }
  let extensions = match m.get("extensions") {
    None => None
    Some(Object(e)) => Some(e)
    Some(_) => return None
  }
  let extra : Map[String, Json] = Map([])
  for k, v in m {
    if k != "message" && k != "locations" && k != "path" && k != "extensions" {
      extra[k] = v
    }
  }
  Some({ message, locations, path, extensions, extra, })
}

///|
/// A GraphQL error raised by the parser, by schema construction, or by a
/// resolver that wants to control the error's message and extensions.
pub(all) suberror GraphQLException {
  GraphQLException(GraphQLError)
}

///|
/// The wrapped error.
pub fn GraphQLException::error(self : GraphQLException) -> GraphQLError {
  match self {
    GraphQLException(e) => e
  }
}

///|
/// Show the error message.
pub impl Show for GraphQLException with fn output(self, logger) {
  logger.write_string(self.error().message)
}

///|
/// Raise a GraphQL error with a message and optional extensions, for use in
/// resolvers (graphql-js `throw new GraphQLError(message, { extensions })`).
pub fn[A] GraphQLException::raise_(
  message : String,
  extensions? : Map[String, Json],
) -> A raise GraphQLException {
  raise GraphQLException(GraphQLError::make(message, extensions?))
}

///|
/// A syntax error at a source offset (graphql-js `syntaxError`).
fn syntax_error(
  source : String,
  offset : Int32,
  description : String,
) -> GraphQLException {
  GraphQLException(
    GraphQLError::make("Syntax Error: " + description, locations=[
      SourceLocation::of(source, offset),
    ]),
  )
}
