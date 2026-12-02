/// - **Overlay**: stdlib-traits — Common incoming HTTP message trait, Schema decoders, and redacted inspection (Effect HttpIncomingMessage).

///|
/// Failure when reading or schema-decoding an incoming HTTP message.
#derive(Eq)
pub(all) suberror IncomingMessageError {
  /// Underlying body reading or parsing error.
  BodyError(HttpBodyError)
  /// Schema validation or decoding failure.
  SchemaError(@Schema.Issue)
}

///|
pub impl Show for IncomingMessageError with fn output(self, logger) {
  match self {
    BodyError(err) => logger.write_string("BodyError(\{@debug.to_string(err)})")
    SchemaError(issue) => logger.write_string("SchemaError(\{issue.format()})")
  }
}

///|
/// Common protocol for incoming HTTP messages (`HttpServerRequest` and
/// `HttpClientResponse`) (Effect HttpIncomingMessage).
pub(open) trait IncomingMessage {
  fn incoming_headers(Self) -> Headers
  fn incoming_remote_address(Self) -> String?
  async fn incoming_bytes(Self) -> @Concurrent.Outcome[Bytes, HttpBodyError] noraise
  fn incoming_stream(Self) -> @Stream.Stream[Bytes, HttpBodyError]
}

///|
pub impl IncomingMessage for HttpServerRequest with fn incoming_headers(self) {
  self.headers
}

///|
pub impl IncomingMessage for HttpServerRequest with fn incoming_remote_address(
  self,
) {
  self.remote_address
}

///|
pub impl IncomingMessage for HttpServerRequest with fn incoming_bytes(self) {
  self.body.bytes()
}

///|
pub impl IncomingMessage for HttpServerRequest with fn incoming_stream(self) {
  self.body.to_stream()
}

///|
pub impl IncomingMessage for HttpClientResponse with fn incoming_headers(self) {
  self.headers
}

///|
pub impl IncomingMessage for HttpClientResponse with fn incoming_remote_address(
  _self,
) {
  None
}

///|
pub impl IncomingMessage for HttpClientResponse with fn incoming_bytes(self) {
  self.body.bytes()
}

///|
pub impl IncomingMessage for HttpClientResponse with fn incoming_stream(self) {
  self.body.to_stream()
}

///|
/// Convert `UrlParams` to a JSON object matching Effect's `RecordFromUrlParams`:
/// single-value keys map to a JSON string and multi-value keys map to an array
/// of JSON strings.
fn url_params_to_json(params : UrlParams) -> Json {
  let obj : Map[String, Json] = Map([])
  for k, values in params.to_record() {
    if values.length() == 1 {
      obj[k] = Json::string(values[0])
    } else {
      obj[k] = Json::array(values.map(v => Json::string(v)))
    }
  }
  Json::object(obj)
}

///|
/// Convert `Headers` to a JSON object of lowercase header names to values.
fn headers_to_json(headers : Headers) -> Json {
  let obj : Map[String, Json] = Map([])
  for pair in headers.to_array() {
    obj[pair.0] = Json::string(pair.1)
  }
  Json::object(obj)
}

///|
/// Convert a `Map[String, String]` (such as parsed cookies) to a JSON object.
fn string_map_to_json(entries : Map[String, String]) -> Json {
  let obj : Map[String, Json] = Map([])
  for k, v in entries {
    obj[k] = Json::string(v)
  }
  Json::object(obj)
}

///|
/// Namespace for decoding and inspecting incoming HTTP messages
/// (Effect HttpIncomingMessage).
pub(all) struct HttpIncomingMessage {}

///|
/// Read an incoming message's JSON body and decode it with `schema`
/// (Effect HttpIncomingMessage.schemaBodyJson).
pub async fn[M : IncomingMessage, A] HttpIncomingMessage::schema_body_json(
  msg : M,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> @Concurrent.Outcome[A, IncomingMessageError] noraise {
  match msg.incoming_bytes() {
    Success(bytes) => {
      let json = try decode_json(bytes) catch {
        err => return Failure(BodyError(err))
      } noraise {
        v => v
      }
      match schema.decode_result(json, errors~, on_excess_property~) {
        Ok(value) => Success(value)
        Err(issue) => Failure(SchemaError(issue))
      }
    }
    Failure(e) => Failure(BodyError(e))
    FailureWithCleanup(e, c) => FailureWithCleanup(BodyError(e), c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Read an incoming message's `application/x-www-form-urlencoded` body and
/// decode it with `schema` (Effect HttpIncomingMessage.schemaBodyUrlParams).
pub async fn[M : IncomingMessage, A] HttpIncomingMessage::schema_body_url_params(
  msg : M,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> @Concurrent.Outcome[A, IncomingMessageError] noraise {
  match msg.incoming_bytes() {
    Success(bytes) => {
      let text = try decode_text(bytes) catch {
        err => return Failure(BodyError(err))
      } noraise {
        v => v
      }
      let json = url_params_to_json(UrlParams::from_string(text))
      match schema.decode_result(json, errors~, on_excess_property~) {
        Ok(value) => Success(value)
        Err(issue) => Failure(SchemaError(issue))
      }
    }
    Failure(e) => Failure(BodyError(e))
    FailureWithCleanup(e, c) => FailureWithCleanup(BodyError(e), c)
    Interrupted(r) => Interrupted(r)
    InterruptedWithCleanup(r, c) => InterruptedWithCleanup(r, c)
    Defect(d) => Defect(d)
  }
}

///|
/// Decode an incoming message's headers with `schema`
/// (Effect HttpIncomingMessage.schemaHeaders).
pub fn[M : IncomingMessage, A] HttpIncomingMessage::schema_headers(
  msg : M,
  schema : @Schema.Schema[A],
  errors~ : @Schema.Errors = All,
  on_excess_property~ : @Schema.OnExcessProperty = Ignore,
) -> Result[A, @Schema.Issue] {
  schema.decode_result(
    headers_to_json(msg.incoming_headers()),
    errors~,
    on_excess_property~,
  )
}

///|
/// Build a redacted JSON representation of an incoming message without reading
/// its body (Effect HttpIncomingMessage.inspect).
pub fn[M : IncomingMessage] HttpIncomingMessage::inspect(
  msg : M,
  extra? : ArrayView[(String, Json)],
  redacted_names? : ArrayView[String],
) -> Json {
  let obj : Map[String, Json] = Map([])
  if extra is Some(pairs) {
    for p in pairs {
      obj[p.0] = p.1
    }
  }
  let redacted = msg.incoming_headers().redact(names?=redacted_names)
  obj["headers"] = headers_to_json(redacted)
  obj["remoteAddress"] = match msg.incoming_remote_address() {
    Some(addr) => Json::string(addr)
    None => Json::null()
  }
  Json::object(obj)
}
