/// - **Overlay**: higher-order — Effect 4.2.0 `HttpApiClient::security_encode`, `HttpApiMiddleware::layer_client_security`, and `HttpApiEndpoint` undeclared path parameter validation.

///|
fn find_eq_index(s : String) -> Int32 {
  for i in 0..<s.length() {
    if s.code_unit_at(i) == '=' {
      return i
    }
  }
  -1
}

///|
/// Return a copy of `request` with `credential` encoded according to `security`
/// (Effect `HttpApiClient.securityEncode` parity).
///
/// - `HttpApiSecurity::basic` sets `Authorization: Basic ...`.
/// - `HttpApiSecurity::http` and `HttpApiSecurity::bearer` set
///   `Authorization: <scheme> <token>`.
/// - `HttpApiSecurity::api_key` sets the declared header, query parameter, or
///   cookie (URI-encoding cookie values and replacing any existing cookie with
///   the same name while preserving other cookies' order).
pub fn HttpApiClient::security_encode(
  request : @Http.HttpClientRequest,
  security : HttpApiSecurity,
  credential : SecurityCredential,
) -> @Http.HttpClientRequest {
  security.encode_security(request, credential)
}

///|
/// Create a client middleware layer that reads a credential via `credential()`
/// on each outgoing request and encodes it using `security`
/// (Effect `HttpApiMiddleware.layerClientSecurity` parity).
pub fn[E] HttpApiMiddleware::layer_client_security(
  security : HttpApiSecurity,
  credential : () -> SecurityCredential,
) -> @Layer.Layer[E] {
  HttpApiMiddleware::layer_client(req => {
    HttpApiClient::security_encode(req, security, credential())
  })
}

///|
fn find_closing_paren(path : String, open_pos : Int32) -> Int32 {
  let len = path.length()
  let mut depth = 0
  let mut i = open_pos
  while i < len {
    let c = path.code_unit_at(i)
    if c == '\\' && i + 1 < len {
      i += 2
      continue
    }
    if c == '(' {
      depth += 1
    } else if c == ')' {
      depth -= 1
      if depth == 0 {
        return i
      }
    }
    i += 1
  }
  len - 1
}

///|
fn is_path_param_follower(cu : UInt16) -> Bool {
  cu == '/' || cu == '?' || cu == '(' || cu == '.' || cu == ':' || cu == '-'
}

///|
fn is_word_code_unit(cu : UInt16) -> Bool {
  let c = cu.to_int()
  (c >= 97 && c <= 122) || // a-z
  (c >= 65 && c <= 90) || // A-Z
  (c >= 48 && c <= 57) || // 0-9
  c == 95 // _
}

///|
fn closed_object_param_keys(
  doc : @Schema.JsonSchemaDocument,
) -> Map[String, Bool]? {
  match doc.schema {
    Object(obj) => {
      if obj.get("type") != Some(@json.Json::string("object")) {
        return None
      }
      // Open record/dictionary schemas allow arbitrary param keys.
      match obj.get("additionalProperties") {
        Some(True) | Some(Object(_)) => return None
        _ => ()
      }
      let keys : Map[String, Bool] = Map([])
      if obj.get("properties") is Some(Object(props)) {
        props.each((k, _v) => keys[k] = true)
      }
      Some(keys)
    }
    _ => None
  }
}

///|
fn find_undeclared_path_params(
  path : String,
  path_schema_doc : @Schema.JsonSchemaDocument?,
) -> Array[String] {
  guard path_schema_doc is Some(doc) else { return [] }
  if !path.contains(":") {
    return []
  }
  guard closed_object_param_keys(doc) is Some(declared) else { return [] }
  let missing : Array[String] = []
  let seen_missing : Map[String, Bool] = Map([])
  let len = path.length()
  let mut i = 0
  while i < len {
    if path.code_unit_at(i) != ':' {
      i += 1
      continue
    }
    // Escaped literal `::`
    if i + 1 < len && path.code_unit_at(i + 1) == ':' {
      i += 2
      continue
    }
    let start = i + 1
    let mut end = start
    while end < len && is_word_code_unit(path.code_unit_at(end)) {
      end += 1
    }
    if end == start {
      i += 1
      continue
    }
    let name = path.clamped_view(start~, end~).to_owned()
    let has_next = end < len
    let next_cu : UInt16 = if has_next { path.code_unit_at(end) } else { 0 }
    if !declared.contains(name) {
      let leading = i == 0 || path.code_unit_at(i - 1) == '/'
      if leading && (!has_next || is_path_param_follower(next_cu)) {
        if !seen_missing.contains(name) {
          seen_missing[name] = true
          missing.push(name)
        }
      } else {
        i = end
        continue
      }
    }
    if has_next && next_cu == '(' {
      i = find_closing_paren(path, end) + 1
    } else {
      i = end
    }
  }
  missing
}

///|
fn format_missing_path_params_error(
  name : String,
  http_method : @Http.HttpMethod,
  path : String,
  missing : Array[String],
) -> String {
  let label = if missing.length() == 1 { "parameter" } else { "parameters" }
  let quoted = missing.map(n => "\":\{n}\"").join(", ")
  "HttpApiEndpoint \"\{name}\" (\{@Http.HttpMethod::to_string(http_method)} \{path}): missing path \{label} \{quoted} in params schema"
}

///|
/// Return any segment-leading `:param` names in `self.path` that are omitted
/// from a closed object `path_schema` (Effect `HttpApiEndpoint` undeclared path
/// param validation parity).
pub fn EndpointSpec::undeclared_path_params(
  self : EndpointSpec,
) -> Array[String] {
  find_undeclared_path_params(self.path, self.path_schema)
}

///|
/// Validate that every segment-leading `:param` in `self.path` is declared in
/// `self.path_schema` when a closed object schema is configured.
pub fn EndpointSpec::validate_path_params(
  self : EndpointSpec,
) -> Result[Unit, String] {
  let missing = self.undeclared_path_params()
  if missing.is_empty() {
    Ok(())
  } else {
    Err(
      format_missing_path_params_error(
        self.name,
        self.http_method,
        self.path,
        missing,
      ),
    )
  }
}

///|
/// Return any segment-leading `:param` names in this endpoint's path that are
/// omitted from a closed object path-parameter schema
/// (Effect `HttpApiEndpoint` undeclared path param validation parity).
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::undeclared_path_params(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> Array[String] {
  if !self.has_path {
    return []
  }
  let doc = self.path_schema.to_json_schema_document(on_excess_property=Reject)
  find_undeclared_path_params(self.path, Some(doc))
}

///|
/// Validate that every segment-leading `:param` in this endpoint's path is
/// declared in its path-parameter schema when a closed object schema is set.
pub fn[Path, Query, Headers, Payload, Success, Err] HttpApiEndpoint::validate_path_params(
  self : HttpApiEndpoint[Path, Query, Headers, Payload, Success, Err],
) -> Result[Unit, String] {
  let missing = self.undeclared_path_params()
  if missing.is_empty() {
    Ok(())
  } else {
    Err(
      format_missing_path_params_error(
        self.name,
        self.http_method,
        self.path,
        missing,
      ),
    )
  }
}
