/// - **Overlay**: builder-values — HTTP payload/response encoding, status, content-type, and parameter schema descriptors.

///|
/// Wire body encoding for an `HttpApiSchema` (Effect `HttpApiSchema.Encoding`).
#derive(Eq, @debug.Debug)
pub(all) enum BodyEncoding {
  Json(content_type~ : String)
  Text(content_type~ : String)
  Bytes(content_type~ : String)
  FormUrlEncoded(content_type~ : String)
  Empty
  Problem(content_type~ : String)
  Multipart(content_type~ : String)
  MultipartStream(content_type~ : String)
  StreamSse(content_type~ : String)
  StreamUint8Array(content_type~ : String)
  StreamNdjson(content_type~ : String)
}

///|
/// MIME content-type associated with this body encoding (`None` for `Empty`).
pub fn BodyEncoding::content_type(self : BodyEncoding) -> String? {
  match self {
    Json(content_type~)
    | Text(content_type~)
    | Bytes(content_type~)
    | FormUrlEncoded(content_type~)
    | Problem(content_type~)
    | Multipart(content_type~)
    | MultipartStream(content_type~)
    | StreamSse(content_type~)
    | StreamUint8Array(content_type~)
    | StreamNdjson(content_type~) => Some(content_type)
    Empty => None
  }
}

///|
/// Short tag name for this body encoding.
pub fn BodyEncoding::tag(self : BodyEncoding) -> String {
  match self {
    Json(_) => "Json"
    Text(_) => "Text"
    Bytes(_) => "Uint8Array"
    FormUrlEncoded(_) => "FormUrlEncoded"
    Empty => "Empty"
    Problem(_) => "Problem"
    Multipart(_) => "Multipart"
    MultipartStream(_) => "MultipartStream"
    StreamSse(_) => "StreamSse"
    StreamUint8Array(_) => "StreamUint8Array"
    StreamNdjson(_) => "StreamNdjson"
  }
}

///|
/// Response value paired with typed response headers (Effect `HttpApiSchema.withHeaders`).
#derive(Eq, @debug.Debug)
pub(all) struct WithHeaders[A, H] {
  body : A
  headers : H
}

///|
/// Construct a `WithHeaders` value pairing a response body and typed headers
/// (Effect `HttpApiSchema.withHeaders`).
pub fn[A, H] HttpApiSchema::with_headers_value(
  body : A,
  headers : H,
) -> WithHeaders[A, H] {
  { body, headers, }
}

///|
/// Return `true` when `value` is a JSON-encoded `WithHeaders` response value
/// carrying both `"body"` and an object `"headers"` member
/// (Effect `HttpApiSchema.isWithHeadersValue`).
pub fn HttpApiSchema::is_with_headers_value(value : @json.Json) -> Bool {
  match value {
    Object(obj) => obj.contains("body") && obj.get("headers") is Some(Object(_))
    _ => false
  }
}

///|
/// Declared body and headers schema metadata extracted from a schema built via
/// `HttpApiSchema::encode_to_with_headers`
/// (Effect `HttpApiSchema.getEncodeToWithHeadersParts`).
#derive(Eq)
pub(all) struct EncodeToWithHeadersParts {
  body : @Schema.JsonSchemaDocument
  headers : @Schema.JsonSchemaDocument
  body_encoding : BodyEncoding
  status_code : Int32?
  is_no_content : Bool
}

///|
/// Reserved SSE event name emitted when an SSE stream terminates with an error
/// (Effect `effect/http-api/stream/failure`).
pub fn HttpApiSchema::stream_failure_event() -> String {
  "effect/http-api/stream/failure"
}

///|
/// An `@Schema.Schema[A]` decorated with HTTP status code, wire encoding,
/// content type, optional response header metadata, and OpenAPI description
/// (Effect `HttpApiSchema`).
pub struct HttpApiSchema[A] {
  priv schema : @Schema.Schema[A]
  priv status_code : Int32?
  priv encoding : BodyEncoding
  priv headers_schema : @Schema.Schema[Map[String, String]]?
  priv headers_json_doc : @Schema.JsonSchemaDocument?
  priv description : String?
  priv is_no_content_flag : Bool
  priv encode_raw : (A) -> Result[@Http.HttpBody, @Schema.Issue]
  priv decode_raw : (Bytes, String?, SlotParseOptions) -> Result[
    A,
    @Schema.Issue,
  ]
  priv encode_headers_raw : ((A) -> Result[@Http.Headers, @Schema.Issue])?
  priv decode_response_raw : ((Bytes, @Http.Headers, SlotParseOptions) -> Result[
    A,
    HttpApiDecodeError,
  ])?
  priv upgrade_protocol : String?
  priv sse_keep_alive : @Concurrent.Duration?
  priv with_headers_parts : EncodeToWithHeadersParts?
}

///|
/// Wrap a `@Schema.Schema[A]` for JSON request/response bodies.
pub fn[A] HttpApiSchema::as_json(
  schema : @Schema.Schema[A],
  content_type~ : String = "application/json",
  status? : Int32,
) -> HttpApiSchema[A] {
  {
    schema,
    status_code: status,
    encoding: Json(content_type~),
    headers_schema: None,
    headers_json_doc: None,
    description: schema.annotations().description,
    is_no_content_flag: false,
    encode_raw: value => {
      match schema.encode_result(value) {
        Ok(j) => Ok(@Http.HttpBody::text(j.stringify(), content_type~))
        Err(issue) => Err(issue)
      }
    },
    decode_raw: (bytes, _ct, options) => {
      let text = @utf8.decode(bytes) catch {
        _ =>
          return Err(
            @Schema.Issue::InvalidValue(
              actual=None,
              message="invalid UTF-8 in JSON body",
            ),
          )
      }
      schema.decode_json_string_result(
        text,
        errors=options.errors,
        on_excess_property=options.on_excess_property,
      )
    },
    encode_headers_raw: None,
    decode_response_raw: None,
    upgrade_protocol: None,
    sse_keep_alive: None,
    with_headers_parts: None,
  }
}

///|
/// Wrap a `@Schema.Schema[String]` (defaulting to `@Schema.Schema::string()`)
/// for `text/plain` request/response bodies.
pub fn HttpApiSchema::as_text(
  schema~ : @Schema.Schema[String] = @Schema.Schema::string(),
  content_type~ : String = "text/plain",
  status? : Int32,
) -> HttpApiSchema[String] {
  {
    schema,
    status_code: status,
    encoding: Text(content_type~),
    headers_schema: None,
    headers_json_doc: None,
    description: schema.annotations().description,
    is_no_content_flag: false,
    encode_raw: value => {
      match schema.validate_result(value) {
        Ok(_) => Ok(@Http.HttpBody::text(value, content_type~))
        Err(issue) => Err(issue)
      }
    },
    decode_raw: (bytes, _ct, options) => {
      let text = @utf8.decode(bytes) catch {
        _ =>
          return Err(
            @Schema.Issue::InvalidValue(
              actual=None,
              message="invalid UTF-8 in text body",
            ),
          )
      }
      schema.decode_result(
        @json.Json::string(text),
        errors=options.errors,
        on_excess_property=options.on_excess_property,
      )
    },
    encode_headers_raw: None,
    decode_response_raw: None,
    upgrade_protocol: None,
    sse_keep_alive: None,
    with_headers_parts: None,
  }
}

///|
/// Wrap a custom type `A` for text request/response bodies using explicit string
/// encoder/decoder functions.
pub fn[A] HttpApiSchema::as_text_with(
  schema : @Schema.Schema[A],
  encode~ : (A) -> String,
  decode~ : (String) -> Result[A, @Schema.Issue],
  content_type~ : String = "text/plain",
  status? : Int32,
) -> HttpApiSchema[A] {
  {
    schema,
    status_code: status,
    encoding: Text(content_type~),
    headers_schema: None,
    headers_json_doc: None,
    description: schema.annotations().description,
    is_no_content_flag: false,
    encode_raw: value => Ok(@Http.HttpBody::text(encode(value), content_type~)),
    decode_raw: (bytes, _ct, _options) => {
      let text = @utf8.decode(bytes) catch {
        _ =>
          return Err(
            @Schema.Issue::InvalidValue(
              actual=None,
              message="invalid UTF-8 in text body",
            ),
          )
      }
      decode(text)
    },
    encode_headers_raw: None,
    decode_response_raw: None,
    upgrade_protocol: None,
    sse_keep_alive: None,
    with_headers_parts: None,
  }
}

///|
/// Schema descriptor for raw binary (`application/octet-stream`) bodies.
#alias(as_uint8_array)
pub fn HttpApiSchema::as_bytes(
  content_type~ : String = "application/octet-stream",
  status? : Int32,
) -> HttpApiSchema[Bytes] {
  let schema = @Schema.Schema::declare_(
    decode=j => {
      match j {
        String(s) => @utf8.encode(s)
        _ => fail("expected binary payload")
      }
    },
    encode=b => @json.Json::string(@base64.encode(b)),
    expected="binary",
    json_schema=@json.Json::object(
      Map([
        ("type", @json.Json::string("string")),
        ("contentEncoding", @json.Json::string("binary")),
      ]),
    ),
  )
  {
    schema,
    status_code: status,
    encoding: Bytes(content_type~),
    headers_schema: None,
    headers_json_doc: None,
    description: None,
    is_no_content_flag: false,
    encode_raw: b => Ok(@Http.HttpBody::uint8_array(b, content_type~)),
    decode_raw: (b, _ct, _options) => Ok(b),
    encode_headers_raw: None,
    decode_response_raw: None,
    upgrade_protocol: None,
    sse_keep_alive: None,
    with_headers_parts: None,
  }
}

///|
/// Wrap a `@Schema.Schema[A]` for `application/x-www-form-urlencoded` bodies.
pub fn[A] HttpApiSchema::as_form_url_encoded(
  schema : @Schema.Schema[A],
  content_type~ : String = "application/x-www-form-urlencoded",
  status? : Int32,
) -> HttpApiSchema[A] {
  {
    schema,
    status_code: status,
    encoding: FormUrlEncoded(content_type~),
    headers_schema: None,
    headers_json_doc: None,
    description: schema.annotations().description,
    is_no_content_flag: false,
    encode_raw: value => {
      match schema.encode_result(value) {
        Ok(Object(obj)) => {
          let pairs : Array[(String, String)] = []
          for k, v in obj {
            match v {
              Array(items) =>
                for item in items {
                  if json_scalar_to_string(item) is Some(s) {
                    pairs.push((k, s))
                  }
                }
              other =>
                if json_scalar_to_string(other) is Some(s) {
                  pairs.push((k, s))
                }
            }
          }
          Ok(
            @Http.HttpBody::text(
              @Http.UrlParams::make(pairs[:]).to_string(),
              content_type~,
            ),
          )
        }
        Ok(_) =>
          Err(
            @Schema.Issue::InvalidType(
              expected="object for form-urlencoded body",
              actual=None,
            ),
          )
        Err(issue) => Err(issue)
      }
    },
    decode_raw: (bytes, _ct, options) => {
      let text = @utf8.decode(bytes) catch {
        _ =>
          return Err(
            @Schema.Issue::InvalidValue(
              actual=None,
              message="invalid UTF-8 in form body",
            ),
          )
      }
      let params = @Http.UrlParams::from_string(text)
      schema.decode_result(
        url_params_to_json(params),
        errors=options.errors,
        on_excess_property=options.on_excess_property,
      )
    },
    encode_headers_raw: None,
    decode_response_raw: None,
    upgrade_protocol: None,
    sse_keep_alive: None,
    with_headers_parts: None,
  }
}

///|
/// Schema descriptor for empty responses carrying a specific status code
/// (defaults to 204 No Content).
#alias(empty)
pub fn HttpApiSchema::as_empty(status~ : Int32 = 204) -> HttpApiSchema[Unit] {
  {
    schema: unit_api_schema(),
    status_code: Some(status),
    encoding: Empty,
    headers_schema: None,
    headers_json_doc: None,
    description: None,
    is_no_content_flag: true,
    encode_raw: _u => Ok(@Http.HttpBody::empty()),
    decode_raw: (_b, _ct, _options) => Ok(()),
    encode_headers_raw: None,
    decode_response_raw: None,
    upgrade_protocol: None,
    sse_keep_alive: None,
    with_headers_parts: None,
  }
}

///|
/// Predefined 204 No Content empty schema.
pub fn HttpApiSchema::no_content() -> HttpApiSchema[Unit] {
  HttpApiSchema::as_empty(status=204)
}

///|
/// Predefined 201 Created empty schema.
pub fn HttpApiSchema::created() -> HttpApiSchema[Unit] {
  HttpApiSchema::as_empty(status=201)
}

///|
/// Predefined 202 Accepted empty schema.
pub fn HttpApiSchema::accepted() -> HttpApiSchema[Unit] {
  HttpApiSchema::as_empty(status=202)
}

///|
/// Mark a schema as a no-content response while synthesizing a decoded client
/// value via `decode` (Effect `HttpApiSchema.asNoContent`).
pub fn[A] HttpApiSchema::as_no_content(
  schema : @Schema.Schema[A],
  decode~ : () -> A,
  status~ : Int32 = 204,
) -> HttpApiSchema[A] {
  {
    schema,
    status_code: Some(status),
    encoding: Empty,
    headers_schema: None,
    headers_json_doc: None,
    description: schema.annotations().description,
    is_no_content_flag: true,
    encode_raw: _v => Ok(@Http.HttpBody::empty()),
    decode_raw: (_b, _ct, _options) => Ok(decode()),
    encode_headers_raw: None,
    decode_response_raw: None,
    upgrade_protocol: None,
    sse_keep_alive: None,
    with_headers_parts: None,
  }
}

///|
/// Wrap a schema as an RFC 9457 `application/problem+json` response
/// (Effect `HttpApiSchema.asProblem`).
pub fn[A] HttpApiSchema::as_problem(
  schema : @Schema.Schema[A],
  status~ : Int32 = 400,
  content_type~ : String = "application/problem+json",
) -> HttpApiSchema[A] {
  {
    schema,
    status_code: Some(status),
    encoding: Problem(content_type~),
    headers_schema: None,
    headers_json_doc: None,
    description: schema.annotations().description,
    is_no_content_flag: false,
    encode_raw: value => {
      match schema.encode_result(value) {
        Ok(j) => Ok(@Http.HttpBody::text(j.stringify(), content_type~))
        Err(issue) => Err(issue)
      }
    },
    decode_raw: (bytes, _ct, options) => {
      let text = @utf8.decode(bytes) catch {
        _ =>
          return Err(
            @Schema.Issue::InvalidValue(
              actual=None,
              message="invalid UTF-8 in problem+json body",
            ),
          )
      }
      schema.decode_json_string_result(
        text,
        errors=options.errors,
        on_excess_property=options.on_excess_property,
      )
    },
    encode_headers_raw: None,
    decode_response_raw: None,
    upgrade_protocol: None,
    sse_keep_alive: None,
    with_headers_parts: None,
  }
}

///|
/// Override the HTTP status code on an `HttpApiSchema`.
pub fn[A] HttpApiSchema::status(
  self : HttpApiSchema[A],
  code : Int32,
) -> HttpApiSchema[A] {
  { ..self, status_code: Some(code), }
}

///|
/// Convenience constructor wrapping a JSON `@Schema.Schema[A]` with an explicit status code.
pub fn[A] HttpApiSchema::status_schema(
  schema : @Schema.Schema[A],
  code : Int32,
) -> HttpApiSchema[A] {
  HttpApiSchema::as_json(schema, status=code)
}

///|
/// Attach response header schema metadata to an `HttpApiSchema` and validate
/// incoming response headers on `HttpApiClient` decode.
pub fn[A] HttpApiSchema::with_headers(
  self : HttpApiSchema[A],
  headers : @Schema.Schema[Map[String, String]],
) -> HttpApiSchema[A] {
  {
    ..self,
    headers_schema: Some(headers),
    headers_json_doc: Some(
      headers.to_json_schema_document(on_excess_property=Reject),
    ),
  }
}

///|
/// Wrap an `HttpApiSchema[A]` with a typed response headers `@Schema.Schema[H]`
/// so server handlers return `WithHeaders[A, H]` (encoding headers onto the
/// HTTP response) and `HttpApiClient` extracts and validates headers into
/// `WithHeaders[A, H]` (Effect `HttpApiSchema.WithHeaders`).
pub fn[A, H] HttpApiSchema::with_typed_headers(
  self : HttpApiSchema[A],
  headers : @Schema.Schema[H],
) -> HttpApiSchema[WithHeaders[A, H]] {
  let inner_doc = self.schema.to_json_schema_document(on_excess_property=Reject)
  let inner_schema = self.schema
  let inner_encode = self.encode_raw
  let inner_decode = self.decode_raw
  let paired_schema : @Schema.Schema[WithHeaders[A, H]] = @Schema.Schema::declare_(
    decode=j => {
      match j {
        Object(obj) => {
          let b_json = match obj.get("body") {
            Some(v) => v
            None => fail("missing body field")
          }
          let h_json = match obj.get("headers") {
            Some(v) => v
            None => @json.Json::object(Map([]))
          }
          let body = match inner_schema.decode_result(b_json) {
            Ok(v) => v
            Err(issue) => fail(issue.format_flat())
          }
          let hdrs = match headers.decode_result(h_json) {
            Ok(v) => v
            Err(issue) => fail(issue.format_flat())
          }
          { body, headers: hdrs, }
        }
        _ => fail("expected WithHeaders object")
      }
    },
    encode=wh => {
      let b = match inner_schema.encode_result(wh.body) {
        Ok(v) => v
        Err(_) => @json.Json::null()
      }
      let h = match headers.encode_result(wh.headers) {
        Ok(v) => v
        Err(_) => @json.Json::object(Map([]))
      }
      @json.Json::object(Map([("body", b), ("headers", h)]))
    },
    expected="WithHeaders",
    json_schema=inner_doc.schema,
  )
  let paired_schema = match inner_schema.annotations().identifier {
    Some(id) => paired_schema.annotate(identifier=id)
    None => paired_schema
  }
  {
    schema: paired_schema,
    status_code: self.status_code,
    encoding: self.encoding,
    headers_schema: None,
    headers_json_doc: Some(
      headers.to_json_schema_document(on_excess_property=Reject),
    ),
    description: self.description,
    is_no_content_flag: self.is_no_content_flag,
    encode_raw: wh => inner_encode(wh.body),
    decode_raw: (bytes, ct, options) => {
      let body = match inner_decode(bytes, ct, options) {
        Ok(v) => v
        Err(issue) => return Err(issue)
      }
      let hdrs = match
        headers.decode_result(
          @json.Json::object(Map([])),
          errors=options.errors,
          on_excess_property=options.on_excess_property,
        ) {
        Ok(h) => h
        Err(issue) => return Err(issue)
      }
      Ok({ body, headers: hdrs, })
    },
    encode_headers_raw: Some(fn(wh) {
      match headers.encode_result(wh.headers) {
        Ok(j) => json_object_to_headers(j)
        Err(issue) => Err(issue)
      }
    }),
    decode_response_raw: Some(fn(bytes, resp_headers, options) {
      let body = match
        inner_decode(bytes, resp_headers.get("content-type"), options) {
        Ok(v) => v
        Err(issue) => return Err(HttpApiDecodeError::from_issue(Body, issue))
      }
      let hdrs = match
        headers.decode_result(
          headers_to_json(resp_headers),
          errors=options.errors,
          on_excess_property=options.on_excess_property,
        ) {
        Ok(h) => h
        Err(issue) =>
          return Err(HttpApiDecodeError::from_issue(ResponseHeaders, issue))
      }
      Ok({ body, headers: hdrs, })
    }),
    upgrade_protocol: self.upgrade_protocol,
    sse_keep_alive: self.sse_keep_alive,
    with_headers_parts: None,
  }
}

///|
/// Rebuild a `WithHeaders` response `HttpApiSchema` with replacement body
/// `schema` and typed `headers` schema while preserving outer status and
/// description overrides from `self`
/// (Effect `HttpApiSchema.rebuildWithHeaders`).
pub fn[A, B, H] HttpApiSchema::rebuild_with_headers(
  self : HttpApiSchema[A],
  schema : HttpApiSchema[B],
  headers : @Schema.Schema[H],
) -> HttpApiSchema[WithHeaders[B, H]] {
  let rebuilt = schema.with_typed_headers(headers)
  let status_code = match self.status_code {
    Some(_) => self.status_code
    None => rebuilt.status_code
  }
  let description = match self.description {
    Some(_) => self.description
    None => rebuilt.description
  }
  { ..rebuilt, status_code, description, }
}

///|
/// Encode a domain type `A` as a `{ body, headers }` HTTP response using
/// `body` for wire status/content-type/body encoding and `headers` for
/// response headers, folding both back into `A` on client decode
/// (Effect `HttpApiSchema.encodeToWithHeaders`).
pub fn[A, B, H] HttpApiSchema::encode_to_with_headers(
  body~ : HttpApiSchema[B],
  headers~ : @Schema.Schema[H],
  decode~ : (WithHeaders[B, H]) -> A,
  encode~ : (A) -> WithHeaders[B, H],
  description? : String,
  identifier? : String,
) -> HttpApiSchema[A] {
  let body_schema = body.schema
  let body_doc = body_schema.to_json_schema_document(on_excess_property=Reject)
  let headers_doc = headers.to_json_schema_document(on_excess_property=Reject)
  let body_encode_raw = body.encode_raw
  let body_decode_raw = body.decode_raw
  let combined_schema : @Schema.Schema[A] = @Schema.Schema::declare_(
    decode=j => {
      match j {
        Object(obj) => {
          let b_json = match obj.get("body") {
            Some(v) => v
            None => @json.Json::null()
          }
          let h_json = match obj.get("headers") {
            Some(v) => v
            None => @json.Json::object(Map([]))
          }
          let b_val = match body_schema.decode_result(b_json) {
            Ok(v) => v
            Err(issue) => fail(issue.format_flat())
          }
          let h_val = match headers.decode_result(h_json) {
            Ok(v) => v
            Err(issue) => fail(issue.format_flat())
          }
          decode({ body: b_val, headers: h_val, })
        }
        _ => fail("expected encodeToWithHeaders { body, headers } object")
      }
    },
    encode=value => {
      let wh = encode(value)
      let b_json = match body_schema.encode_result(wh.body) {
        Ok(v) => v
        Err(issue) => fail(issue.format_flat())
      }
      let h_json = match headers.encode_result(wh.headers) {
        Ok(v) => v
        Err(issue) => fail(issue.format_flat())
      }
      @json.Json::object(Map([("body", b_json), ("headers", h_json)]))
    },
    expected=identifier.unwrap_or("EncodeToWithHeaders"),
    json_schema=body_doc.schema,
  )
  let annotated_schema = match identifier {
    Some(id) => combined_schema.annotate(identifier=id)
    None =>
      match body_schema.annotations().identifier {
        Some(id) => combined_schema.annotate(identifier=id)
        None => combined_schema
      }
  }
  let parts : EncodeToWithHeadersParts = {
    body: body_doc,
    headers: headers_doc,
    body_encoding: body.encoding,
    status_code: body.status_code,
    is_no_content: body.is_no_content_flag,
  }
  {
    schema: annotated_schema,
    status_code: body.status_code,
    encoding: body.encoding,
    headers_schema: None,
    headers_json_doc: Some(headers_doc),
    description: match description {
      Some(_) => description
      None => body.description
    },
    is_no_content_flag: body.is_no_content_flag,
    encode_raw: value => body_encode_raw(encode(value).body),
    decode_raw: (bytes, ct, options) => {
      let b_val = match body_decode_raw(bytes, ct, options) {
        Ok(v) => v
        Err(issue) => return Err(issue)
      }
      let h_val = match
        headers.decode_result(
          @json.Json::object(Map([])),
          errors=options.errors,
          on_excess_property=options.on_excess_property,
        ) {
        Ok(h) => h
        Err(issue) => return Err(issue)
      }
      Ok(decode({ body: b_val, headers: h_val, }))
    },
    encode_headers_raw: Some(fn(value) {
      match headers.encode_result(encode(value).headers) {
        Ok(j) => json_object_to_headers(j)
        Err(issue) => Err(issue)
      }
    }),
    decode_response_raw: Some(fn(bytes, resp_headers, options) {
      let b_val = match
        body_decode_raw(bytes, resp_headers.get("content-type"), options) {
        Ok(v) => v
        Err(issue) => return Err(HttpApiDecodeError::from_issue(Body, issue))
      }
      let h_val = match
        headers.decode_result(
          headers_to_json(resp_headers),
          errors=options.errors,
          on_excess_property=options.on_excess_property,
        ) {
        Ok(h) => h
        Err(issue) =>
          return Err(HttpApiDecodeError::from_issue(ResponseHeaders, issue))
      }
      Ok(decode({ body: b_val, headers: h_val, }))
    }),
    upgrade_protocol: None,
    sse_keep_alive: body.sse_keep_alive,
    with_headers_parts: Some(parts),
  }
}

///|
/// Return the declared body and headers schema parts attached by
/// `HttpApiSchema::encode_to_with_headers`, or `None` for any other schema
/// (Effect `HttpApiSchema.getEncodeToWithHeadersParts`).
pub fn[A] HttpApiSchema::get_encode_to_with_headers_parts(
  self : HttpApiSchema[A],
) -> EncodeToWithHeadersParts? {
  self.with_headers_parts
}

///|
/// Rebuild an HTTP/1.1 `101 Switching Protocols` connection-upgrade response
/// schema for `protocol` with optional custom `101` response `headers`
/// (Effect `HttpApiSchema.rebuildUpgrade`).
pub fn HttpApiSchema::rebuild_upgrade(
  protocol : String,
  headers? : @Schema.Schema[Map[String, String]],
) -> HttpApiSchema[Unit] {
  {
    schema: unit_api_schema(),
    status_code: Some(101),
    encoding: Empty,
    headers_schema: headers,
    headers_json_doc: headers.map(h => {
      h.to_json_schema_document(on_excess_property=Reject)
    }),
    description: Some("Switching Protocols (\{protocol})"),
    is_no_content_flag: true,
    encode_raw: _u => Ok(@Http.HttpBody::empty()),
    decode_raw: (_b, _ct, _options) => Ok(()),
    encode_headers_raw: None,
    decode_response_raw: None,
    upgrade_protocol: Some(protocol),
    sse_keep_alive: None,
    with_headers_parts: None,
  }
}

///|
/// Return `true` when this `HttpApiSchema` represents an HTTP/1.1 `101`
/// connection upgrade (Effect `HttpApiSchema.isUpgrade`).
pub fn[A] HttpApiSchema::is_upgrade(self : HttpApiSchema[A]) -> Bool {
  self.upgrade_protocol is Some(_)
}

///|
/// Return the negotiated upgrade protocol name if this schema was built with
/// `HttpApiSchema::rebuild_upgrade`, or `None` otherwise.
pub fn[A] HttpApiSchema::upgrade_protocol(self : HttpApiSchema[A]) -> String? {
  self.upgrade_protocol
}

///|
/// Attach an OpenAPI description to an `HttpApiSchema`.
pub fn[A] HttpApiSchema::annotate(
  self : HttpApiSchema[A],
  description? : String,
) -> HttpApiSchema[A] {
  {
    ..self,
    description: match description {
      Some(_) => description
      None => self.description
    },
  }
}

///|
/// Resolved HTTP success status code (defaults to 204 for empty responses, 200 otherwise).
#alias(get_status_success_schema)
pub fn[A] HttpApiSchema::get_status_success(self : HttpApiSchema[A]) -> Int32 {
  match self.status_code {
    Some(code) => code
    None => if self.is_no_content_flag { 204 } else { 200 }
  }
}

///|
/// Resolved HTTP error status code (defaults to 500).
#alias(get_status_error_schema)
pub fn[A] HttpApiSchema::get_status_error(self : HttpApiSchema[A]) -> Int32 {
  self.status_code.unwrap_or(500)
}

///|
/// Payload encoding metadata for this schema.
pub fn[A] HttpApiSchema::get_payload_encoding(
  self : HttpApiSchema[A],
) -> BodyEncoding {
  self.encoding
}

///|
/// Response encoding metadata for this schema.
#alias(get_response_encoding_schema)
pub fn[A] HttpApiSchema::get_response_encoding(
  self : HttpApiSchema[A],
) -> BodyEncoding {
  self.encoding
}

///|
/// Whether this schema represents an empty / no-content response.
pub fn[A] HttpApiSchema::is_no_content(self : HttpApiSchema[A]) -> Bool {
  self.is_no_content_flag
}

///|
/// Underlying `@Schema.Schema[A]`.
pub fn[A] HttpApiSchema::schema(self : HttpApiSchema[A]) -> @Schema.Schema[A] {
  self.schema
}

///|
/// Optional response headers schema attached via `with_headers`.
#alias(get_with_headers_annotation)
pub fn[A] HttpApiSchema::headers_schema(
  self : HttpApiSchema[A],
) -> @Schema.Schema[Map[String, String]]? {
  self.headers_schema
}

///|
fn[A] HttpApiSchema::headers_json_schema_doc(
  self : HttpApiSchema[A],
) -> @Schema.JsonSchemaDocument? {
  match self.headers_json_doc {
    Some(doc) => Some(doc)
    None =>
      match self.headers_schema {
        Some(hs) => Some(hs.to_json_schema_document(on_excess_property=Reject))
        None => None
      }
  }
}

///|
/// Whether response headers metadata is attached to this schema.
pub fn[A] HttpApiSchema::is_with_headers(self : HttpApiSchema[A]) -> Bool {
  self.headers_schema is Some(_) || self.headers_json_doc is Some(_)
}

///|
/// Optional OpenAPI description for this schema.
pub fn[A] HttpApiSchema::description(self : HttpApiSchema[A]) -> String? {
  self.description
}

///|
/// Encode a typed value into an `@Http.HttpBody`.
pub fn[A] HttpApiSchema::encode_body(
  self : HttpApiSchema[A],
  value : A,
) -> Result[@Http.HttpBody, @Schema.Issue] {
  (self.encode_raw)(value)
}

///|
/// Encode response headers attached via `with_typed_headers` (empty headers if none).
pub fn[A] HttpApiSchema::encode_response_headers(
  self : HttpApiSchema[A],
  value : A,
) -> Result[@Http.Headers, @Schema.Issue] {
  match self.encode_headers_raw {
    Some(f) => f(value)
    None => Ok(@Http.Headers::empty())
  }
}

///|
/// Decode raw body bytes into a typed value `A`.
pub fn[A] HttpApiSchema::decode_body(
  self : HttpApiSchema[A],
  bytes : Bytes,
) -> Result[A, @Schema.Issue] {
  (self.decode_raw)(bytes, None, SlotParseOptions::default())
}

///|
/// Decode raw body bytes into a typed value `A` with explicit content-type
/// hint (e.g. multipart boundary) and `SlotParseOptions`.
pub fn[A] HttpApiSchema::decode_body_with_options(
  self : HttpApiSchema[A],
  bytes : Bytes,
  content_type? : String,
  options~ : SlotParseOptions = SlotParseOptions::default(),
) -> Result[A, @Schema.Issue] {
  (self.decode_raw)(bytes, content_type, options)
}

///|
/// Decode both response body bytes and response headers (validating any
/// headers declared via `with_headers` or `with_typed_headers`).
pub fn[A] HttpApiSchema::decode_response_parts(
  self : HttpApiSchema[A],
  bytes : Bytes,
  headers : @Http.Headers,
  options~ : SlotParseOptions = SlotParseOptions::default(),
) -> Result[A, HttpApiDecodeError] {
  match self.decode_response_raw {
    Some(f) => f(bytes, headers, options)
    None => {
      let body = match
        (self.decode_raw)(bytes, headers.get("content-type"), options) {
        Ok(v) => v
        Err(issue) => return Err(HttpApiDecodeError::from_issue(Body, issue))
      }
      if self.headers_schema is Some(hs) {
        match
          hs.decode_result(
            headers_to_json(headers),
            errors=options.errors,
            on_excess_property=options.on_excess_property,
          ) {
          Ok(_) => ()
          Err(issue) =>
            return Err(HttpApiDecodeError::from_issue(ResponseHeaders, issue))
        }
      }
      Ok(body)
    }
  }
}

///|
/// Export this schema as a Draft 2020-12 JSON Schema document. Struct
/// objects default to `additionalProperties: false` (`on_excess_property`
/// `Reject`), as Effect's OpenAPI generation exports them
/// (`onExcessProperty: "error"`).
pub fn[A] HttpApiSchema::to_json_schema_document(
  self : HttpApiSchema[A],
  on_excess_property~ : @Schema.OnExcessProperty = Reject,
) -> @Schema.JsonSchemaDocument {
  self.schema.to_json_schema_document(on_excess_property~)
}

///|
/// Named path/query/header parameter descriptor backed by `@Schema.Schema[A]`.
pub struct HttpApiParam[A] {
  name : String
  schema : @Schema.Schema[A]
  description : String?
}

///|
/// Define a named parameter schema (`HttpApiSchema::param`).
pub fn[A] HttpApiSchema::param(
  name : String,
  schema : @Schema.Schema[A],
  description? : String,
) -> HttpApiParam[A] {
  { name, schema, description, }
}

///|
/// Decode a raw string parameter value using this parameter's schema.
pub fn[A] HttpApiParam::decode(
  self : HttpApiParam[A],
  raw : String,
) -> Result[A, @Schema.Issue] {
  self.schema.decode_result(@json.Json::string(raw))
}

///|
/// Encode a typed parameter value to its string wire form.
pub fn[A] HttpApiParam::encode(
  self : HttpApiParam[A],
  value : A,
) -> Result[String, @Schema.Issue] {
  match self.schema.encode_result(value) {
    Ok(j) =>
      match json_scalar_to_string(j) {
        Some(s) => Ok(s)
        None =>
          Err(
            @Schema.Issue::InvalidValue(
              actual=Some(j),
              message="parameter encoded to null",
            ),
          )
      }
    Err(issue) => Err(issue)
  }
}

///|
/// Build a single-field `@Schema.Schema[A]` matching `{ <name>: <schema> }` for
/// ergonomic path/query/header decoding.
pub fn[A] HttpApiParam::to_object_schema(
  self : HttpApiParam[A],
) -> @Schema.Schema[A] {
  let base = @Schema.Schema::struct1(
    @Schema.Field::required(self.name, self.schema),
    build=v => v,
    deconstruct=v => v,
  )
  match self.description {
    Some(desc) => base.annotate(description=desc)
    None => base
  }
}

///|
fn extract_multipart_boundary_from_bytes(bytes : Bytes) -> String? {
  if bytes.length() < 3 || bytes[0] != b'-' || bytes[1] != b'-' {
    return None
  }
  let buf : Array[Byte] = []
  let mut i = 2
  while i < bytes.length() {
    let b = bytes[i]
    if b == b'\r' || b == b'\n' {
      break
    }
    buf.push(b)
    i += 1
  }
  let raw = @utf8.decode(Bytes::from_array(buf[:])) catch { _ => return None }
  let trimmed = trim_whitespace(raw)
  let clean = if trimmed.has_suffix("--") && trimmed.length() > 2 {
    slice_str(trimmed, 0, trimmed.length() - 2)
  } else {
    trimmed
  }
  if clean.is_empty() {
    None
  } else {
    Some(clean)
  }
}

///|
fn multipart_content_type_header(
  content_type : String?,
  bytes : Bytes,
) -> String? {
  if content_type is Some(ct) && to_lower_ascii(ct).contains("boundary=") {
    return Some(ct)
  }
  match extract_multipart_boundary_from_bytes(bytes) {
    Some(boundary) => Some("multipart/form-data; boundary=\{boundary}")
    None => None
  }
}

///|
fn encode_json_to_form_data(value : @json.Json) -> @Http.FormData {
  let mut form = @Http.FormData::empty()
  match value {
    Object(obj) =>
      for k, v in obj {
        match v {
          Null => ()
          String(s) => form = form.append_field(k, s)
          Number(_, ..) | True | False =>
            if json_scalar_to_string(v) is Some(s) {
              form = form.append_field(k, s)
            }
          Array(items) =>
            for item in items {
              match item {
                Null => ()
                String(s) => form = form.append_field(k, s)
                Number(_, ..) | True | False =>
                  if json_scalar_to_string(item) is Some(s) {
                    form = form.append_field(k, s)
                  }
                other =>
                  form = form.append_field(
                    k,
                    other.stringify(),
                    content_type="application/json",
                  )
              }
            }
          Object(_) =>
            form = form.append_field(
              k,
              v.stringify(),
              content_type="application/json",
            )
        }
      }
    String(s) => form = form.append_field("value", s)
    Null => ()
    other =>
      form = form.append_field(
        "value",
        other.stringify(),
        content_type="application/json",
      )
  }
  form
}

///|
fn concat_byte_chunks(chunks : Array[Bytes]) -> Bytes {
  if chunks.is_empty() {
    return b""
  }
  if chunks.length() == 1 {
    return chunks[0]
  }
  let out : Array[Byte] = []
  for chunk in chunks {
    for b in chunk {
      out.push(b)
    }
  }
  Bytes::from_array(out[:])
}

///|
fn parse_multipart_to_entries(
  bytes : Bytes,
  content_type : String?,
) -> Result[Array[@Http.FormDataEntry], @Schema.Issue] {
  let ct_header = match multipart_content_type_header(content_type, bytes) {
    Some(ct) => ct
    None =>
      return Err(
        @Schema.Issue::InvalidValue(
          actual=None,
          message="missing multipart/form-data boundary",
        ),
      )
  }
  let entries : Array[@Http.FormDataEntry] = []
  let parse_err : Ref[String?] = { val: None, }
  let parser = @Http.MultipartParser::make(
    headers=@Http.Headers::from_input([("content-type", ct_header)]),
    on_field=(info, field_bytes) => {
      let val = @Http.MultipartParser::decode_field(info, field_bytes[:])
      entries.push(
        @Http.FormDataEntry::TextField(
          name=info.name,
          value=val,
          content_type=Some(info.content_type),
        ),
      )
    },
    on_file=info => {
      let chunks : Array[Bytes] = []
      fn(chunk) {
        match chunk {
          Some(b) => chunks.push(b)
          None =>
            entries.push(
              @Http.FormDataEntry::FileField(
                name=info.name,
                filename=info.filename.unwrap_or(info.name),
                content_type=info.content_type,
                data=concat_byte_chunks(chunks),
              ),
            )
        }
      }
    },
    on_error=err => parse_err.val = Some(Show::to_string(err)),
    on_done=() => (),
  )
  parser.write(bytes[:])
  parser.end()
  if parse_err.val is Some(msg) {
    return Err(@Schema.Issue::InvalidValue(actual=None, message=msg))
  }
  Ok(entries)
}

///|
fn multipart_entries_to_json(
  entries : Array[@Http.FormDataEntry],
) -> @json.Json {
  let grouped : Map[String, Array[@json.Json]] = Map([])
  let push_val = fn(name : String, v : @json.Json) {
    match grouped.get(name) {
      Some(arr) => arr.push(v)
      None => grouped[name] = [v]
    }
  }
  for entry in entries {
    match entry {
      TextField(name~, value~, content_type~) => {
        let jval = match content_type {
          Some(ct) if to_lower_ascii(ct).contains("application/json") =>
            @json.parse(value) catch {
              _ => @json.Json::string(value)
            }
          _ => @json.Json::string(value)
        }
        push_val(name, jval)
      }
      FileField(name~, filename~, content_type~, data~) => {
        let file_obj : Map[String, @json.Json] = Map([
          ("key", @json.Json::string(name)),
          ("name", @json.Json::string(filename)),
          ("contentType", @json.Json::string(content_type)),
          ("data", @json.Json::string(@base64.encode(data))),
          ("size", @json.Json::number(data.length().to_double())),
        ])
        push_val(name, @json.Json::object(file_obj))
      }
    }
  }
  let out : Map[String, @json.Json] = Map([])
  for k, vals in grouped {
    if vals.length() == 1 {
      out[k] = vals[0]
    } else if vals.length() > 1 {
      out[k] = @json.Json::array(vals)
    }
  }
  @json.Json::object(out)
}

///|
fn[A] make_multipart_schema_impl(
  schema : @Schema.Schema[A],
  encoding : BodyEncoding,
  base_content_type : String,
  status : Int32?,
) -> HttpApiSchema[A] {
  {
    schema,
    status_code: status,
    encoding,
    headers_schema: None,
    headers_json_doc: None,
    description: schema.annotations().description,
    is_no_content_flag: false,
    encode_raw: value => {
      match schema.encode_result(value) {
        Ok(j) => {
          let form = encode_json_to_form_data(j)
          let (encoded_ct, body_bytes) = form.encode()
          let final_ct = if base_content_type == "multipart/form-data" ||
            to_lower_ascii(base_content_type).contains("boundary=") {
            encoded_ct
          } else {
            // Preserve custom multipart subtype while retaining generated boundary
            let boundary_suffix = if encoded_ct.has_prefix(
                "multipart/form-data",
              ) {
              slice_str(encoded_ct, 19, encoded_ct.length())
            } else {
              ""
            }
            "\{base_content_type}\{boundary_suffix}"
          }
          Ok(@Http.HttpBody::uint8_array(body_bytes, content_type=final_ct))
        }
        Err(issue) => Err(issue)
      }
    },
    decode_raw: (bytes, ct, options) => {
      let entries = match parse_multipart_to_entries(bytes, ct) {
        Ok(es) => es
        Err(issue) => return Err(issue)
      }
      let obj_json = multipart_entries_to_json(entries)
      match
        schema.decode_result(
          obj_json,
          errors=options.errors,
          on_excess_property=options.on_excess_property,
        ) {
        Ok(v) => Ok(v)
        Err(obj_issue) => {
          // Support scalar schemas wrapped in a single "value" multipart field
          if entries.length() == 1 {
            if entries[0] is TextField(name="value", value~, content_type~) {
              let scalar_json = match content_type {
                Some(ct_val) if to_lower_ascii(ct_val).contains(
                    "application/json",
                  ) =>
                  @json.parse(value) catch {
                    _ => @json.Json::string(value)
                  }
                _ => @json.Json::string(value)
              }
              if schema.decode_result(
                  scalar_json,
                  errors=options.errors,
                  on_excess_property=options.on_excess_property,
                )
                is Ok(v) {
                return Ok(v)
              }
            }
          }
          Err(obj_issue)
        }
      }
    },
    encode_headers_raw: None,
    decode_response_raw: None,
    upgrade_protocol: None,
    sse_keep_alive: None,
    with_headers_parts: None,
  }
}

///|
/// Wrap a `@Schema.Schema[A]` for `multipart/form-data` payloads (Effect `HttpApiSchema.asMultipart`).
pub fn[A] HttpApiSchema::as_multipart(
  schema : @Schema.Schema[A],
  content_type~ : String = "multipart/form-data",
  status? : Int32,
) -> HttpApiSchema[A] {
  make_multipart_schema_impl(
    schema,
    Multipart(content_type~),
    content_type,
    status,
  )
}

///|
/// Wrap a `@Schema.Schema[A]` for streaming `multipart/form-data` payloads
/// (Effect `HttpApiSchema.asMultipartStream`).
pub fn[A] HttpApiSchema::as_multipart_stream(
  schema : @Schema.Schema[A],
  content_type~ : String = "multipart/form-data",
  status? : Int32,
) -> HttpApiSchema[A] {
  make_multipart_schema_impl(
    schema,
    MultipartStream(content_type~),
    content_type,
    status,
  )
}

///|
/// Schema descriptor for direct `@Http.FormData` multipart/form-data payloads
/// preserving both text fields and binary file uploads losslessly.
pub fn HttpApiSchema::as_multipart_form_data(
  content_type~ : String = "multipart/form-data",
  status? : Int32,
) -> HttpApiSchema[@Http.FormData] {
  let schema : @Schema.Schema[@Http.FormData] = @Schema.Schema::declare_(
    decode=_j => @Http.FormData::empty(),
    encode=form => multipart_entries_to_json(form.entries),
    expected="multipart/form-data",
    json_schema=@json.Json::object(
      Map([("type", @json.Json::string("object"))]),
    ),
  )
  {
    schema,
    status_code: status,
    encoding: Multipart(content_type~),
    headers_schema: None,
    headers_json_doc: None,
    description: None,
    is_no_content_flag: false,
    encode_raw: form => Ok(@Http.HttpBody::form_data(form)),
    decode_raw: (bytes, ct, _options) => {
      match parse_multipart_to_entries(bytes, ct) {
        Ok(entries) => {
          let mut form = @Http.FormData::empty()
          for entry in entries {
            match entry {
              TextField(name~, value~, content_type~) =>
                form = form.append_field(name, value, content_type?)
              FileField(name~, filename~, content_type~, data~) =>
                form = form.append_file(name, filename, data, content_type~)
            }
          }
          Ok(form)
        }
        Err(issue) => Err(issue)
      }
    },
    encode_headers_raw: None,
    decode_response_raw: None,
    upgrade_protocol: None,
    sse_keep_alive: None,
    with_headers_parts: None,
  }
}

///|
fn[A] decode_sse_event_data(
  schema : @Schema.Schema[A],
  data : String,
  options : SlotParseOptions,
) -> Result[A, @Schema.Issue] {
  let parsed : @json.Json = @json.parse(data) catch {
    _ => @json.Json::string(data)
  }
  match
    schema.decode_result(
      parsed,
      errors=options.errors,
      on_excess_property=options.on_excess_property,
    ) {
    Ok(v) => Ok(v)
    Err(issue) =>
      match parsed {
        String(_) => Err(issue)
        _ =>
          match
            schema.decode_result(
              @json.Json::string(data),
              errors=options.errors,
              on_excess_property=options.on_excess_property,
            ) {
            Ok(v) => Ok(v)
            Err(_) => Err(issue)
          }
      }
  }
}

///|
/// Format a single typed value `A` as a wire-format Server-Sent Events frame.
pub fn[A] HttpApiSchema::encode_sse_event(
  self : HttpApiSchema[A],
  value : A,
  event~ : String = "message",
  id? : String,
) -> Result[String, @Schema.Issue] {
  match self.schema.encode_result(value) {
    Ok(j) =>
      Ok(
        @Encoding.Sse::encoder().write(
          @Encoding.SseAnyEvent::Event({ event, id, data: j.stringify(), }),
        ),
      )
    Err(issue) => Err(issue)
  }
}

///|
/// Format a typed stream error `E` as a reserved
/// `event: effect/http-api/stream/failure` SSE frame.
pub fn[E] HttpApiSchema::encode_sse_failure(
  error_schema : @Schema.Schema[E],
  error : E,
) -> Result[String, @Schema.Issue] {
  match error_schema.encode_result(error) {
    Ok(j) =>
      Ok(
        @Encoding.Sse::encoder().write(
          @Encoding.SseAnyEvent::Event({
            event: HttpApiSchema::stream_failure_event(),
            id: None,
            data: j.stringify(),
          }),
        ),
      )
    Err(issue) => Err(issue)
  }
}

///|
/// Wrap a `@Schema.Schema[A]` for Server-Sent Events (`text/event-stream`) streaming bodies.
pub fn[A] HttpApiSchema::as_stream_sse(
  schema : @Schema.Schema[A],
  content_type~ : String = "text/event-stream",
  status? : Int32,
  keep_alive? : @Concurrent.Duration,
) -> HttpApiSchema[A] {
  {
    schema,
    status_code: status,
    encoding: StreamSse(content_type~),
    headers_schema: None,
    headers_json_doc: None,
    description: schema.annotations().description,
    is_no_content_flag: false,
    encode_raw: value => {
      match schema.encode_result(value) {
        Ok(j) => {
          let framed = @Encoding.Sse::encoder().write(
            @Encoding.SseAnyEvent::Event({
              event: "message",
              id: None,
              data: j.stringify(),
            }),
          )
          Ok(@Http.HttpBody::text(framed, content_type~))
        }
        Err(issue) => Err(issue)
      }
    },
    decode_raw: (bytes, _ct, options) => {
      let text = @utf8.decode(bytes) catch {
        _ =>
          return Err(
            @Schema.Issue::InvalidValue(
              actual=None,
              message="invalid UTF-8 in SSE body",
            ),
          )
      }
      let events : Array[@Encoding.SseEvent] = []
      let parser = @Encoding.Sse::make_parser(fn(ev) {
        if ev is Event(e) {
          events.push(e)
        }
      })
      if parser.feed(text) is Some(err) {
        return Err(
          @Schema.Issue::InvalidValue(actual=None, message=err.to_string()),
        )
      }
      if events.is_empty() {
        return Err(
          @Schema.Issue::InvalidValue(
            actual=None,
            message="empty SSE response body",
          ),
        )
      }
      for ev in events {
        if ev.event == HttpApiSchema::stream_failure_event() {
          return Err(
            @Schema.Issue::InvalidValue(
              actual=None,
              message="SSE stream failure: \{ev.data}",
            ),
          )
        }
      }
      decode_sse_event_data(schema, events[0].data, options)
    },
    encode_headers_raw: None,
    decode_response_raw: None,
    upgrade_protocol: None,
    sse_keep_alive: keep_alive,
    with_headers_parts: None,
  }
}

///|
/// Encode a `@Stream.Stream[A, E]` as a UTF-8 SSE byte stream, emitting a
/// `event: effect/http-api/stream/failure` terminal frame on stream failure.
pub fn[A, E] HttpApiSchema::encode_sse_stream(
  self : HttpApiSchema[A],
  stream : @Stream.Stream[A, E],
  error_schema? : @Schema.Schema[E],
) -> @Stream.Stream[Bytes, @Http.HttpBodyError] {
  let item_schema = self.schema
  let enc = @Encoding.Sse::encoder()
  let failure_event_name = HttpApiSchema::stream_failure_event()
  let encoded : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_pull((
      scope,
      group,
    ) => {
      let up = stream.to_pull(scope, group)
      let done : Ref[Bool] = { val: false, }
      @Stream.Pull::new(() => {
        if done.val {
          return @Stream.PullStep::End
        }
        match up.next() {
          Emit(items) => {
            let out : Array[Bytes] = []
            for item in items {
              match item_schema.encode_result(item) {
                Ok(j) => {
                  let frame = enc.write(
                    @Encoding.SseAnyEvent::Event({
                      event: "message",
                      id: None,
                      data: j.stringify(),
                    }),
                  )
                  out.push(@utf8.encode(frame))
                }
                Err(issue) => {
                  done.val = true
                  let err_json = HttpApiDecodeError::from_issue(Body, issue).to_json()
                  let frame = enc.write(
                    @Encoding.SseAnyEvent::Event({
                      event: failure_event_name,
                      id: None,
                      data: err_json.stringify(),
                    }),
                  )
                  out.push(@utf8.encode(frame))
                  return @Stream.PullStep::Emit(out)
                }
              }
            }
            @Stream.PullStep::Emit(out)
          }
          End => {
            done.val = true
            @Stream.PullStep::End
          }
          Halt(cause) => {
            done.val = true
            if cause.is_interrupted_only() {
              return @Stream.PullStep::Halt(
                cause.map_error(_ => {
                  @Http.HttpBodyError::StreamError("SSE stream interrupted")
                }),
              )
            }
            let data_str = match (cause.first_failure(), error_schema) {
              (Some(err), Some(es)) =>
                match es.encode_result(err) {
                  Ok(j) => j.stringify()
                  Err(issue) =>
                    HttpApiDecodeError::from_issue(Body, issue)
                    .to_json()
                    .stringify()
                }
              (Some(_), None) =>
                @json.Json::object(
                  Map([
                    ("_tag", @json.Json::string("StreamFailure")),
                    ("message", @json.Json::string("stream failed")),
                  ]),
                ).stringify()
              (None, _) => {
                let msg = match cause.find_die() {
                  Some(d) => d.message
                  None => "stream halted"
                }
                @json.Json::object(
                  Map([
                    ("_tag", @json.Json::string("Defect")),
                    ("message", @json.Json::string(msg)),
                  ]),
                ).stringify()
              }
            }
            let frame = enc.write(
              @Encoding.SseAnyEvent::Event({
                event: failure_event_name,
                id: None,
                data: data_str,
              }),
            )
            @Stream.PullStep::Emit([@utf8.encode(frame)])
          }
        }
      })
    },
  )
  match self.sse_keep_alive {
    Some(interval) if interval.to_millis() is Some(ms) && ms > 0L => {
      let keep_alive_bytes = @utf8.encode(": keepalive\n\n")
      let keep_alive_stream : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::tick(
          interval,
        )
        .drop(1)
        .map(_ => keep_alive_bytes)
      encoded.merge_halt(keep_alive_stream, halt_strategy=Left)
    }
    _ => encoded
  }
}

///|
/// Decode a UTF-8 SSE byte stream into a typed `@Stream.Stream[A, HttpApiClientError[E]]`,
/// converting `event: effect/http-api/stream/failure` frames into typed `ApiError` failures.
pub fn[A, E] HttpApiSchema::decode_sse_stream(
  self : HttpApiSchema[A],
  stream : @Stream.Stream[Bytes, @Http.HttpClientError],
  error_schema? : @Schema.Schema[E],
  options~ : SlotParseOptions = SlotParseOptions::default(),
) -> @Stream.Stream[A, HttpApiClientError[E]] {
  let item_schema = self.schema
  let failure_event_name = HttpApiSchema::stream_failure_event()
  let text_stream = stream
    .map_error(err => HttpApiClientError::TransportError(err))
    .decode_utf8(on_invalid=msg => {
      HttpApiClientError::DecodeError(
        status=200,
        error=HttpApiDecodeError::new(Body, msg),
      )
    })
  @Stream.Stream::from_pull((scope, group) => {
    let up = text_stream.to_pull(scope, group)
    let pending : Array[@Encoding.SseEvent] = []
    let parse_err : Ref[HttpApiClientError[E]?] = { val: None, }
    let done : Ref[Bool] = { val: false, }
    let parser = @Encoding.Sse::make_parser(fn(ev) {
      match ev {
        Event(e) => pending.push(e)
        Retry(_) => ()
      }
    })
    let drain_pending = fn() -> @Stream.PullStep[A, HttpApiClientError[E]]? {
      let decoded : Array[A] = []
      while !pending.is_empty() {
        let ev = pending.remove(0)
        if ev.event == failure_event_name {
          if !decoded.is_empty() {
            // Re-insert failure event so caller receives preceding items first
            pending.insert(0, ev)
            return Some(@Stream.PullStep::Emit(decoded))
          }
          done.val = true
          match error_schema {
            Some(es) =>
              match
                es.decode_json_string_result(
                  ev.data,
                  errors=options.errors,
                  on_excess_property=options.on_excess_property,
                ) {
                Ok(err_val) =>
                  return Some(
                    @Stream.PullStep::Halt(
                      @Concurrent.Cause::fail(
                        HttpApiClientError::ApiError(status=200, error=err_val),
                      ),
                    ),
                  )
                Err(_) => {
                  let parsed : @json.Json? = Some(@json.parse(ev.data)) catch {
                    _ => None
                  }
                  if parsed is Some(j) &&
                    HttpApiDecodeError::from_json(j) is Some(derr) {
                    return Some(
                      @Stream.PullStep::Halt(
                        @Concurrent.Cause::fail(
                          HttpApiClientError::DecodeError(
                            status=200,
                            error=derr,
                          ),
                        ),
                      ),
                    )
                  }
                  return Some(
                    @Stream.PullStep::Halt(
                      @Concurrent.Cause::fail(
                        HttpApiClientError::UnexpectedStatus(
                          status=200,
                          body=ev.data,
                        ),
                      ),
                    ),
                  )
                }
              }
            None =>
              return Some(
                @Stream.PullStep::Halt(
                  @Concurrent.Cause::fail(
                    HttpApiClientError::UnexpectedStatus(
                      status=200,
                      body=ev.data,
                    ),
                  ),
                ),
              )
          }
        }
        match decode_sse_event_data(item_schema, ev.data, options) {
          Ok(val) => decoded.push(val)
          Err(issue) => {
            if !decoded.is_empty() {
              // Re-insert failing event so caller receives preceding items first
              pending.insert(0, ev)
              return Some(@Stream.PullStep::Emit(decoded))
            }
            done.val = true
            return Some(
              @Stream.PullStep::Halt(
                @Concurrent.Cause::fail(
                  HttpApiClientError::DecodeError(
                    status=200,
                    error=HttpApiDecodeError::from_issue(Body, issue),
                  ),
                ),
              ),
            )
          }
        }
      }
      if !decoded.is_empty() {
        Some(@Stream.PullStep::Emit(decoded))
      } else {
        None
      }
    }
    @Stream.Pull::new(() => {
      if done.val {
        return @Stream.PullStep::End
      }
      if !pending.is_empty() {
        if drain_pending() is Some(step) {
          return step
        }
      }
      if parse_err.val is Some(err) {
        done.val = true
        return @Stream.PullStep::Halt(@Concurrent.Cause::fail(err))
      }
      for ;; {
        match up.next() {
          Emit(chunks) => {
            for chunk in chunks {
              if parser.feed(chunk) is Some(sse_err) {
                parse_err.val = Some(
                  HttpApiClientError::DecodeError(
                    status=200,
                    error=HttpApiDecodeError::new(Body, sse_err.to_string()),
                  ),
                )
                break
              }
            }
            if !pending.is_empty() {
              if drain_pending() is Some(step) {
                return step
              }
            }
            if parse_err.val is Some(err) {
              done.val = true
              return @Stream.PullStep::Halt(@Concurrent.Cause::fail(err))
            }
          }
          End => {
            done.val = true
            return @Stream.PullStep::End
          }
          Halt(cause) => {
            done.val = true
            return @Stream.PullStep::Halt(cause)
          }
        }
      }
    })
  })
}

///|
/// Schema descriptor for streaming raw binary (`application/octet-stream`) bodies.
pub fn HttpApiSchema::as_stream_uint8_array(
  content_type~ : String = "application/octet-stream",
  status? : Int32,
) -> HttpApiSchema[Bytes] {
  let base = HttpApiSchema::as_bytes(content_type~, status?)
  { ..base, encoding: StreamUint8Array(content_type~), }
}

///|
/// Adapt a raw `@Stream.Stream[Bytes, E]` into an `@Http.HttpBody`-compatible byte stream.
pub fn[E] HttpApiSchema::encode_bytes_stream(
  stream : @Stream.Stream[Bytes, E],
) -> @Stream.Stream[Bytes, @Http.HttpBodyError] {
  stream.map_error(_err => {
    @Http.HttpBodyError::StreamError("byte stream failed")
  })
}

///|
/// Adapt a raw response byte stream into `@Stream.Stream[Bytes, HttpApiClientError[E]]`.
pub fn[E] HttpApiSchema::decode_bytes_stream(
  stream : @Stream.Stream[Bytes, @Http.HttpClientError],
) -> @Stream.Stream[Bytes, HttpApiClientError[E]] {
  stream.map_error(err => HttpApiClientError::TransportError(err))
}

///|
/// Wrap a `@Schema.Schema[A]` for streaming NDJSON (`application/x-ndjson`) bodies.
pub fn[A] HttpApiSchema::as_stream_ndjson(
  schema : @Schema.Schema[A],
  content_type~ : String = "application/x-ndjson",
  status? : Int32,
) -> HttpApiSchema[A] {
  {
    schema,
    status_code: status,
    encoding: StreamNdjson(content_type~),
    headers_schema: None,
    headers_json_doc: None,
    description: schema.annotations().description,
    is_no_content_flag: false,
    encode_raw: value => {
      match schema.encode_result(value) {
        Ok(j) => Ok(@Http.HttpBody::text("\{j.stringify()}\n", content_type~))
        Err(issue) => Err(issue)
      }
    },
    decode_raw: (bytes, _ct, options) => {
      let text = @utf8.decode(bytes) catch {
        _ =>
          return Err(
            @Schema.Issue::InvalidValue(
              actual=None,
              message="invalid UTF-8 in NDJSON body",
            ),
          )
      }
      let items = @Encoding.Ndjson::parse_all(text, ignore_empty_lines=true) catch {
        err =>
          return Err(
            @Schema.Issue::InvalidValue(actual=None, message=err.to_string()),
          )
      }
      if items.is_empty() {
        return Err(
          @Schema.Issue::InvalidValue(actual=None, message="empty NDJSON body"),
        )
      }
      schema.decode_result(
        items[0],
        errors=options.errors,
        on_excess_property=options.on_excess_property,
      )
    },
    encode_headers_raw: None,
    decode_response_raw: None,
    upgrade_protocol: None,
    sse_keep_alive: None,
    with_headers_parts: None,
  }
}

///|
/// Encode a `@Stream.Stream[A, E]` as a newline-delimited JSON UTF-8 byte stream.
pub fn[A, E] HttpApiSchema::encode_ndjson_stream(
  self : HttpApiSchema[A],
  stream : @Stream.Stream[A, E],
) -> @Stream.Stream[Bytes, @Http.HttpBodyError] {
  let item_schema = self.schema
  @Stream.Stream::from_pull((scope, group) => {
    let up = stream.to_pull(scope, group)
    @Stream.Pull::new(() => {
      match up.next() {
        Emit(items) => {
          let out : Array[Bytes] = []
          for item in items {
            match item_schema.encode_result(item) {
              Ok(j) => out.push(@utf8.encode("\{j.stringify()}\n"))
              Err(issue) =>
                return @Stream.PullStep::Halt(
                  @Concurrent.Cause::fail(
                    @Http.HttpBodyError::JsonError(issue.format_flat()),
                  ),
                )
            }
          }
          @Stream.PullStep::Emit(out)
        }
        End => @Stream.PullStep::End
        Halt(cause) =>
          if cause.is_interrupted_only() {
            @Stream.PullStep::Halt(
              cause.map_error(_ => {
                @Http.HttpBodyError::StreamError("NDJSON stream interrupted")
              }),
            )
          } else {
            @Stream.PullStep::Halt(
              @Concurrent.Cause::fail(
                @Http.HttpBodyError::StreamError("NDJSON stream failed"),
              ),
            )
          }
      }
    })
  })
}

///|
/// Decode a newline-delimited JSON byte stream into a typed
/// `@Stream.Stream[A, HttpApiClientError[E]]`.
pub fn[A, E] HttpApiSchema::decode_ndjson_stream(
  self : HttpApiSchema[A],
  stream : @Stream.Stream[Bytes, @Http.HttpClientError],
  options~ : SlotParseOptions = SlotParseOptions::default(),
) -> @Stream.Stream[A, HttpApiClientError[E]] {
  let item_schema = self.schema
  let json_stream = stream
    .map_error(err => HttpApiClientError::TransportError(err))
    .decode_utf8(on_invalid=msg => {
      HttpApiClientError::DecodeError(
        status=200,
        error=HttpApiDecodeError::new(Body, msg),
      )
    })
    .ndjson_decode(on_invalid=msg => {
      HttpApiClientError::DecodeError(
        status=200,
        error=HttpApiDecodeError::new(Body, msg),
      )
    })
  @Stream.Stream::from_pull((scope, group) => {
    let up = json_stream.to_pull(scope, group)
    @Stream.Pull::new(() => {
      match up.next() {
        Emit(items) => {
          let out : Array[A] = []
          for j in items {
            match
              item_schema.decode_result(
                j,
                errors=options.errors,
                on_excess_property=options.on_excess_property,
              ) {
              Ok(val) => out.push(val)
              Err(issue) =>
                return @Stream.PullStep::Halt(
                  @Concurrent.Cause::fail(
                    HttpApiClientError::DecodeError(
                      status=200,
                      error=HttpApiDecodeError::from_issue(Body, issue),
                    ),
                  ),
                )
            }
          }
          @Stream.PullStep::Emit(out)
        }
        End => @Stream.PullStep::End
        Halt(cause) => @Stream.PullStep::Halt(cause)
      }
    })
  })
}

///|
/// Return `true` when this `HttpApiSchema` carries any streaming body encoding
/// (Effect `HttpApiSchema.isStreamSchema`).
pub fn[A] HttpApiSchema::is_stream_schema(self : HttpApiSchema[A]) -> Bool {
  match self.encoding {
    MultipartStream(_) | StreamSse(_) | StreamUint8Array(_) | StreamNdjson(_) =>
      true
    _ => false
  }
}

///|
/// Return `true` when this `HttpApiSchema` uses the SSE streaming body encoding
/// (Effect `HttpApiSchema.isStreamSse`).
pub fn[A] HttpApiSchema::is_stream_sse(self : HttpApiSchema[A]) -> Bool {
  self.encoding is StreamSse(_)
}

///|
/// Configured SSE keep-alive comment interval, when set on as_stream_sse
/// (Effect HttpApiSchema.StreamSse keepAlive).
pub fn[A] HttpApiSchema::sse_keep_alive(
  self : HttpApiSchema[A],
) -> @Concurrent.Duration? {
  self.sse_keep_alive
}

///|
/// Return `true` when this `HttpApiSchema` uses the raw byte-stream body encoding
/// (Effect `HttpApiSchema.isStreamUint8Array`).
pub fn[A] HttpApiSchema::is_stream_uint8_array(self : HttpApiSchema[A]) -> Bool {
  self.encoding is StreamUint8Array(_)
}

///|
/// Return `true` when this `HttpApiSchema` uses the NDJSON streaming body encoding
/// (Effect `HttpApiSchema.isStreamNdjson`).
pub fn[A] HttpApiSchema::is_stream_ndjson(self : HttpApiSchema[A]) -> Bool {
  self.encoding is StreamNdjson(_)
}
