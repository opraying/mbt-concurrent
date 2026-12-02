///|
test "Wave4 HttpStatus::from_literal maps all standard Effect status literals" {
  assert_eq(@Http.HttpStatus::from_literal("Continue"), Some(100))
  assert_eq(@Http.HttpStatus::from_literal("OK"), Some(200))
  assert_eq(@Http.HttpStatus::from_literal("Ok"), Some(200))
  assert_eq(@Http.HttpStatus::from_literal("Created"), Some(201))
  assert_eq(@Http.HttpStatus::from_literal("NoContent"), Some(204))
  assert_eq(@Http.HttpStatus::from_literal("TemporaryRedirect"), Some(307))
  assert_eq(@Http.HttpStatus::from_literal("BadRequest"), Some(400))
  assert_eq(@Http.HttpStatus::from_literal("NotFound"), Some(404))
  assert_eq(@Http.HttpStatus::from_literal("Conflict"), Some(409))
  assert_eq(@Http.HttpStatus::from_literal("ImATeapot"), Some(418))
  assert_eq(@Http.HttpStatus::from_literal("TooManyRequests"), Some(429))
  assert_eq(@Http.HttpStatus::from_literal("InternalServerError"), Some(500))
  assert_eq(@Http.HttpStatus::from_literal("ServiceUnavailable"), Some(503))
  assert_eq(
    @Http.HttpStatus::from_literal("NetworkAuthenticationRequired"),
    Some(511),
  )
  assert_eq(@Http.HttpStatus::from_literal("UnknownStatus"), None)
}

///|
async test "Wave4 HttpBody::{raw, json_schema} and HttpClientRequest::schema_body_json" {
  let raw_default = @Http.HttpBody::raw(b"hello")
  assert_eq(raw_default.content_type(), Some("application/octet-stream"))
  assert_eq(raw_default.content_length(), Some(5L))
  assert_eq(raw_default.to_bytes(), Success(b"hello"))

  let raw_override = @Http.HttpBody::raw(
    b"abc",
    content_type="application/vnd.custom",
    content_length=10L,
  )
  assert_eq(raw_override.content_type(), Some("application/vnd.custom"))
  assert_eq(raw_override.content_length(), Some(10L))
  assert_eq(raw_override.to_bytes(), Success(b"abc"))

  let user_schema = @Schema.Schema::struct2(
    @Schema.Field::required("name", @Schema.Schema::non_empty_string()),
    @Schema.Field::required("age", @Schema.Schema::int()),
    build=(n, a) => (n, a),
    deconstruct=p => p,
  )
  let body = @Http.HttpBody::json_schema(user_schema, ("Ada", 36))
  assert_eq(body.content_type(), Some("application/json"))
  let bytes = match body.to_bytes() {
    Success(b) => b
    _ => fail("expected body bytes")
  }
  assert_eq(
    @json.parse(@utf8.decode(bytes)),
    Json::object({ "name": Json::string("Ada"), "age": Json::number(36.0) }),
  )

  let req = @Http.HttpClientRequest::post("https://example.com/users").schema_body_json(
    user_schema,
    ("Grace", 40),
  )
  assert_eq(req.headers.get("content-type"), Some("application/json"))
  assert_true(req.headers.has("content-length"))

  let encode_failed = try {
    let _ = @Http.HttpBody::json_schema(user_schema, ("", 10))
    false
  } catch {
    @Http.HttpBodyError::JsonError(_) => true
    _ => false
  }
  assert_true(encode_failed)
}

///|
async test "Wave4 HttpClientResponse::{schema_json, schema_no_body}" {
  let req = @Http.HttpClientRequest::get("https://example.com/item")
  let resp = @Http.HttpClientResponse::make(
    req,
    201,
    headers=@Http.Headers::from_input([("x-request-id", "req-9")][:]),
    body=@Http.HttpBody::json(Json::object({ "id": Json::number(7.0) })),
  )
  let full_schema = @Schema.Schema::struct3(
    @Schema.Field::required("status", @Schema.Schema::int()),
    @Schema.Field::required(
      "headers",
      @Schema.Schema::struct1(
        @Schema.Field::required("x-request-id", @Schema.Schema::string()),
        build=v => v,
        deconstruct=v => v,
      ),
    ),
    @Schema.Field::required(
      "body",
      @Schema.Schema::struct1(
        @Schema.Field::required("id", @Schema.Schema::int()),
        build=v => v,
        deconstruct=v => v,
      ),
    ),
    build=(s, h, b) => (s, h, b),
    deconstruct=t => t,
  )
  match resp.schema_json(full_schema) {
    Success((status, req_id, id)) => {
      assert_eq(status, 201)
      assert_eq(req_id, "req-9")
      assert_eq(id, 7)
    }
    _ => fail("expected Success from schema_json")
  }

  let no_body_schema = @Schema.Schema::struct2(
    @Schema.Field::required("status", @Schema.Schema::int()),
    @Schema.Field::required(
      "headers",
      @Schema.Schema::struct1(
        @Schema.Field::required("x-request-id", @Schema.Schema::string()),
        build=v => v,
        deconstruct=v => v,
      ),
    ),
    build=(s, h) => (s, h),
    deconstruct=p => p,
  )
  let (s2, h2) = resp.schema_no_body(no_body_schema)
  assert_eq(s2, 201)
  assert_eq(h2, "req-9")
}

///|
async test "Wave4 HttpServerResponse::{schema_json, raw}" {
  let item_schema = @Schema.Schema::struct1(
    @Schema.Field::required("ok", @Schema.Schema::bool()),
    build=v => v,
    deconstruct=v => v,
  )
  let resp = @Http.HttpServerResponse::schema_json(
    item_schema,
    true,
    status=201,
    content_type="application/problem+json",
  )
  assert_eq(resp.status, 201)
  assert_eq(resp.body.content_type(), Some("application/problem+json"))
  assert_eq(resp.body.to_bytes(), Success(b"{\"ok\":true}"))

  let cookies = @Http.Cookies::empty().set("sid", "xyz")
  let raw_resp = @Http.HttpServerResponse::raw(
    b"bin",
    status=202,
    status_text="Accepted",
    headers=@Http.Headers::from_input([("x-raw", "1")][:]),
    cookies~,
    content_type="application/octet-stream",
  )
  assert_eq(raw_resp.status, 202)
  assert_eq(raw_resp.status_text, Some("Accepted"))
  assert_eq(raw_resp.headers.get("x-raw"), Some("1"))
  assert_eq(raw_resp.cookies.get_value("sid"), Some("xyz"))
  assert_eq(raw_resp.body.to_bytes(), Success(b"bin"))
}

///|
async test "Wave4 HttpRouter::{schema_json, schema_no_body, schema_params, schema_path_params, provide_request}" {
  let req_schema = @Schema.Schema::struct4(
    @Schema.Field::required("method", @Schema.Schema::string()),
    @Schema.Field::required(
      "headers",
      @Schema.Schema::struct1(
        @Schema.Field::required("x-injected", @Schema.Schema::string()),
        build=v => v,
        deconstruct=v => v,
      ),
    ),
    @Schema.Field::required(
      "pathParams",
      @Schema.Schema::struct1(
        @Schema.Field::required("id", @Schema.Schema::int_from_string()),
        build=v => v,
        deconstruct=v => v,
      ),
    ),
    @Schema.Field::required(
      "body",
      @Schema.Schema::struct1(
        @Schema.Field::required("title", @Schema.Schema::string()),
        build=v => v,
        deconstruct=v => v,
      ),
    ),
    build=(m, h, id, t) => (m, h, id, t),
    deconstruct=v => v,
  )
  let no_body_schema = @Schema.Schema::struct2(
    @Schema.Field::required("method", @Schema.Schema::string()),
    @Schema.Field::required("url", @Schema.Schema::string()),
    build=(m, u) => (m, u),
    deconstruct=p => p,
  )
  let merged_params_schema = @Schema.Schema::struct2(
    @Schema.Field::required("id", @Schema.Schema::string()),
    @Schema.Field::required("tab", @Schema.Schema::string()),
    build=(id, tab) => (id, tab),
    deconstruct=p => p,
  )
  let path_only_schema = @Schema.Schema::struct1(
    @Schema.Field::required("id", @Schema.Schema::int_from_string()),
    build=v => v,
    deconstruct=v => v,
  )

  let router = @Http.HttpRouter::empty()
    .post("/items/:id", async fn(req) {
      let (m, h, id, title) = match
        @Http.HttpRouter::schema_json(req, req_schema) {
        Success(v) => v
        Failure(e) => return Failure(e)
        _ => return Failure(@Http.HttpServerError::ServeError("unexpected"))
      }
      let (nb_m, _nb_url) = @Http.HttpRouter::schema_no_body(
        req, no_body_schema,
      ) catch {
        err => return Failure(err)
      }
      let (merged_id, tab) = @Http.HttpRouter::schema_params(
        req, merged_params_schema,
      ) catch {
        err => return Failure(err)
      }
      let path_id = @Http.HttpRouter::schema_path_params(req, path_only_schema) catch {
        err => return Failure(err)
      }
      Success(
        @Http.HttpServerResponse::text(
          "\{m}/\{nb_m}/\{h}/\{id}/\{merged_id}/\{path_id}/\{tab}/\{title}",
        ),
      )
    })
    .provide_request(req => {
      if req.headers.get("x-deny") is Some(_) {
        Failure(
          @Http.HttpServerError::ResponseError(
            method_=req.http_method,
            url=req.url,
            status=403,
            description="forbidden",
          ),
        )
      } else {
        Success(req.modify(headers=req.headers.set("x-injected", "ok")))
      }
    })

  // Note: query has id=query-override, but path param :id=42 must win in schema_params.
  let ok_req = @Http.HttpServerRequest::make(
    Post,
    "/items/42?id=query-override&tab=details",
    body=@Http.HttpBody::json(Json::object({ "title": Json::string("hello") })),
  )
  match router.handle(ok_req) {
    Success(resp) => {
      assert_eq(resp.status, 200)
      assert_eq(
        resp.body.to_bytes(),
        Success(b"POST/POST/ok/42/42/42/details/hello"),
      )
    }
    _ => fail("expected Success response")
  }

  let denied_req = @Http.HttpServerRequest::make(
    Post,
    "/items/42",
    headers=@Http.Headers::from_input([("x-deny", "1")][:]),
    body=@Http.HttpBody::json(Json::object({ "title": Json::string("hello") })),
  )
  match router.handle(denied_req) {
    Failure(@Http.HttpServerError::ResponseError(status=403, ..)) => ()
    _ => fail("expected 403 ResponseError")
  }
}

///|
async test "Wave4 HttpServerRequest::{schema_body_form, schema_body_multipart, schema_body_form_json}" {
  let form_schema = @Schema.Schema::struct2(
    @Schema.Field::required("user", @Schema.Schema::string()),
    @Schema.Field::required("role", @Schema.Schema::string()),
    build=(u, r) => (u, r),
    deconstruct=p => p,
  )
  let url_req = @Http.HttpServerRequest::make(
    Post,
    "/submit",
    body=@Http.HttpBody::url_params(
      @Http.UrlParams::make([("user", "alice"), ("role", "admin")][:]),
    ),
  )
  match url_req.schema_body_form(form_schema) {
    Success((u, r)) => {
      assert_eq(u, "alice")
      assert_eq(r, "admin")
    }
    _ => fail("expected Success for urlencoded form")
  }

  let form_data = @Http.FormData::empty()
    .append_field("user", "bob")
    .append_field("role", "editor")
    .append_field("payload", "{\"count\":3}")
    .append_file("avatar", "pic.txt", b"img-bytes", content_type="text/plain")
  let mp_req = @Http.HttpServerRequest::make(
    Post,
    "/upload",
    body=@Http.HttpBody::form_data(form_data),
  )
  match mp_req.schema_body_form(form_schema) {
    Success((u, r)) => {
      assert_eq(u, "bob")
      assert_eq(r, "editor")
    }
    _ => fail("expected Success for multipart form")
  }

  let mp_schema = @Schema.Schema::struct2(
    @Schema.Field::required("user", @Schema.Schema::string()),
    @Schema.Field::required(
      "avatar",
      @Schema.Schema::array(@Http.Multipart::persisted_file_schema()),
    ),
    build=(u, files) => (u, files),
    deconstruct=p => p,
  )
  let fs = @Platform.FileSystem::memory()
  let mp_req2 = @Http.HttpServerRequest::make(
    Post,
    "/upload",
    body=@Http.HttpBody::form_data(form_data),
  )
  let (mp_out, _) = @Async.with_async_scope(Sequential, 5000, async fn(scope) {
    mp_req2.schema_body_multipart(mp_schema, fs, scope)
  })
  match mp_out {
    Success((u, files)) => {
      assert_eq(u, "bob")
      assert_eq(files.length(), 1)
      assert_eq(files[0].name, "pic.txt")
    }
    _ => fail("expected Success for schema_body_multipart")
  }

  let payload_schema = @Schema.Schema::struct1(
    @Schema.Field::required("count", @Schema.Schema::int()),
    build=c => c,
    deconstruct=c => c,
  )
  let mp_req3 = @Http.HttpServerRequest::make(
    Post,
    "/upload",
    body=@Http.HttpBody::form_data(form_data),
  )
  assert_eq(
    mp_req3.schema_body_form_json(payload_schema, "payload"),
    Success(3),
  )

  let url_json_req = @Http.HttpServerRequest::make(
    Post,
    "/submit-json",
    body=@Http.HttpBody::url_params(
      @Http.UrlParams::make([("payload", "{\"count\":9}")][:]),
    ),
  )
  assert_eq(
    url_json_req.schema_body_form_json(payload_schema, "payload"),
    Success(9),
  )

  match url_json_req.schema_body_form_json(payload_schema, "missing") {
    Failure(@Http.HttpServerError::RequestParseError(..)) => ()
    _ => fail("expected RequestParseError for missing field")
  }
}
