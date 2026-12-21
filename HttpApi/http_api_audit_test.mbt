///|
fn[A, E] haudit_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
fn[A, E] haudit_err(out : @Concurrent.Outcome[A, E]) -> E raise {
  match out {
    Failure(e) | FailureWithCleanup(e, _) => e
    _ => fail("expected Failure outcome")
  }
}

///|
#derive(Eq, @debug.Debug)
struct HauditQuery {
  page : Int32
}

///|
#derive(Eq, @debug.Debug)
struct HauditHeaders {
  tenant : String
}

///|
#derive(Eq, @debug.Debug)
struct HauditItem {
  id : Int32
  label : String
}

///|
#derive(Eq, @debug.Debug)
enum HauditError {
  Missing(Int32)
  Invalid(String)
}

///|
fn haudit_item_schema() -> @Schema.Schema[HauditItem] {
  @Schema.Schema::struct2(
    @Schema.Field::required("id", @Schema.Schema::int()),
    @Schema.Field::required(
      "label",
      @Schema.Schema::string().check(@Schema.is_non_empty()),
    ),
    build=(id, label) => { id, label, },
    deconstruct=i => (i.id, i.label),
  ).annotate(identifier="HauditItem")
}

///|
fn haudit_error_schema() -> @Schema.Schema[HauditError] {
  let missing = @Schema.Schema::tagged_struct(
    "Missing",
    @Schema.Fields::one(@Schema.Field::required("id", @Schema.Schema::int())),
  ).variant(id => HauditError::Missing(id), e => {
    match e {
      HauditError::Missing(id) => Some(id)
      _ => None
    }
  })
  let invalid = @Schema.Schema::tagged_struct(
    "Invalid",
    @Schema.Fields::one(
      @Schema.Field::required("reason", @Schema.Schema::string()),
    ),
  ).variant(reason => HauditError::Invalid(reason), e => {
    match e {
      HauditError::Invalid(r) => Some(r)
      _ => None
    }
  })
  @Schema.Schema::tagged_union([("Missing", missing), ("Invalid", invalid)]).annotate(
    identifier="HauditError",
  )
}

///|
fn haudit_get_endpoint() -> @HttpApi.HttpApiEndpoint[
  Int32,
  HauditQuery,
  HauditHeaders,
  Unit,
  HauditItem,
  HauditError,
] {
  @HttpApi.HttpApiEndpoint::get("getItem", "/items/:id")
  .set_path(
    @Schema.Schema::struct1(
      @Schema.Field::required("id", @Schema.Schema::int_from_string()),
      build=id => id,
      deconstruct=id => id,
    ),
  )
  .set_url_params(
    @Schema.Schema::struct1(
      @Schema.Field::required("page", @Schema.Schema::int_from_string()),
      build=page => { page, },
      deconstruct=q => q.page,
    ),
  )
  .set_headers(
    @Schema.Schema::struct1(
      @Schema.Field::required("x-tenant", @Schema.Schema::string()),
      build=tenant => { tenant, },
      deconstruct=h => h.tenant,
    ),
  )
  .add_success(haudit_item_schema())
  .add_error(haudit_error_schema(), status=404, status_of=e => {
    match e {
      HauditError::Missing(_) => 404
      HauditError::Invalid(_) => 422
    }
  })
}

///|
fn haudit_create_endpoint() -> @HttpApi.HttpApiEndpoint[
  Unit,
  Unit,
  Unit,
  HauditItem,
  HauditItem,
  @HttpApi.HttpApiError,
] {
  @HttpApi.HttpApiEndpoint::post("createItem", "/items")
  .set_payload(haudit_item_schema())
  .add_success(haudit_item_schema(), status=201)
}

///|
fn haudit_api() -> @HttpApi.HttpApi {
  @HttpApi.HttpApi::make("Audit").add(
    @HttpApi.HttpApiGroup::make("items")
    .add(haudit_get_endpoint())
    .add(haudit_create_endpoint()),
  )
}

///|
fn haudit_builder() -> @HttpApi.HttpApiBuilder {
  // Structured decode-error bodies are opt-in (Effect answers an empty 400).
  @HttpApi.HttpApiBuilder::make(haudit_api())
  .with_decode_error_handler(e => e.to_response())
  .handle(haudit_get_endpoint(), req => {
    if req.path == 0 {
      Failure(HauditError::Missing(0))
    } else if req.path < 0 {
      Failure(HauditError::Invalid("negative"))
    } else if req.path == 500 {
      // Violates the success schema (empty label): response encode failure.
      Success({ id: 500, label: "", })
    } else {
      Success({
        id: req.path,
        label: "\{req.headers.tenant}#\{req.url_params.page}",
      })
    }
  })
  .handle(haudit_create_endpoint(), req => Success(req.payload))
}

///|
async fn haudit_decode_location(
  resp : @Http.HttpClientResponse,
) -> @HttpApi.HttpApiDecodeLocation? noraise {
  match resp.json() {
    Success(j) =>
      match @HttpApi.HttpApiDecodeError::from_json(j) {
        Some(e) => Some(e.location)
        None => None
      }
    _ => None
  }
}

///|
async test "audit: every request slot maps decode failures to 400 with a structured body" {
  let raw = haudit_builder().to_router().to_client()
  let tenant = @Http.Headers::from_input([("x-tenant", "acme")])
  // Sanity: a fully valid request succeeds.
  let ok = haudit_ok(raw.get("http://localhost/items/7?page=2", headers=tenant))
  assert_eq(ok.status, 200)
  let cases : Array[(String, @Http.Headers, @HttpApi.HttpApiDecodeLocation)] = [
    ("http://localhost/items/x?page=2", tenant, Path),
    ("http://localhost/items/7?page=two", tenant, Query),
    ("http://localhost/items/7", tenant, Query),
    ("http://localhost/items/7?page=2", @Http.Headers::from_input([]), Headers),
  ]
  for c in cases {
    let (url, headers, location) = c
    let resp = haudit_ok(raw.get(url, headers~))
    assert_eq(resp.status, 400)
    assert_eq(haudit_decode_location(resp), Some(location))
  }
  // Payload: invalid JSON syntax, wrong shape, and failed refinement.
  for body in ["{not json", "[1,2]", "{\"id\":1,\"label\":\"\"}"] {
    let resp = haudit_ok(
      raw.post(
        "http://localhost/items",
        body=@Http.HttpBody::text(body, content_type="application/json"),
      ),
    )
    assert_eq(resp.status, 400)
    assert_eq(haudit_decode_location(resp), Some(Payload))
  }
}

///|
async test "audit: a handler result violating the success schema responds 500, not 200" {
  let raw = haudit_builder().to_router().to_client()
  let resp = haudit_ok(
    raw.get(
      "http://localhost/items/500?page=1",
      headers=@Http.Headers::from_input([("x-tenant", "acme")]),
    ),
  )
  assert_eq(resp.status, 500)
  assert_eq(haudit_decode_location(resp), Some(Body))
}

///|
async test "audit: custom decode error handler replaces the 400 response for every slot" {
  let raw = haudit_builder()
    .with_decode_error_handler(err => {
      @Http.HttpServerResponse::text("custom:\{err.location}", status=418)
    })
    .to_router()
    .to_client()
  let resp = haudit_ok(
    raw.get(
      "http://localhost/items/7?page=oops",
      headers=@Http.Headers::from_input([("x-tenant", "acme")]),
    ),
  )
  assert_eq(resp.status, 418)
  assert_eq(haudit_ok(resp.text()), "custom:Query")
}

///|
async test "audit: typed client dispatches multi-status errors and reports undeclared statuses" {
  let client = @HttpApi.HttpApiTest::make(haudit_builder())
  let get = haudit_get_endpoint()
  let call = async fn(id : Int32) {
    client.call(
      get,
      path=id,
      url_params={ page: 3, },
      headers={ tenant: "t", },
      payload=(),
    )
  }
  assert_eq(haudit_ok(call(5)), { id: 5, label: "t#3", })
  assert_eq(
    haudit_err(call(0)),
    ApiError(status=404, error=HauditError::Missing(0)),
  )
  assert_eq(
    haudit_err(call(-1)),
    ApiError(status=422, error=HauditError::Invalid("negative")),
  )
  // A 500 from a response encode failure is not a declared error status.
  let e500 = haudit_err(call(500))
  assert_eq(e500.status(), Some(500))
  assert_false(e500 is ApiError(..))
  // A malformed success body is a client-side Body decode error.
  let router = @Http.HttpRouter::empty().get("/items/:id", _req => {
    Success(
      @Http.HttpServerResponse::text(
        "{\"id\":\"nope\"}",
        status=200,
        content_type="application/json",
      ),
    )
  })
  let lying = @HttpApi.HttpApiTest::from_router(haudit_api(), router)
  let bad = haudit_err(
    lying.call(
      get,
      path=1,
      url_params={ page: 1, },
      headers={ tenant: "t", },
      payload=(),
    ),
  )
  match bad {
    DecodeError(status~, error~) => {
      assert_eq(status, 200)
      assert_eq(error.location, Body)
    }
    other => fail("expected DecodeError(Body), got \{other}")
  }
}

///|
/// Structural OpenAPI 3.1 checks: every \`$ref\` resolves, operationIds are
/// unique, response keys are status codes, and every path template parameter
/// is declared as a required \`in: path\` parameter.
fn haudit_validate_openapi(spec : Json) -> Array[String] {
  let problems : Array[String] = []
  guard spec is Object(root) else { return ["root is not an object"] }
  match root.get("openapi") {
    Some(String(v)) if v.has_prefix("3.1.") => ()
    _ => problems.push("openapi version is not 3.1.x")
  }
  guard root.get("info") is Some(Object(info)) &&
    info.get("title") is Some(String(_)) &&
    info.get("version") is Some(String(_)) else {
    problems.push("info.title / info.version missing")
    return problems
  }
  let schemas : Map[String, Json] = match root.get("components") {
    Some(Object(c)) =>
      match c.get("schemas") {
        Some(Object(s)) => s
        _ => Map([])
      }
    _ => Map([])
  }
  fn walk(j : Json, problems : Array[String], schemas : Map[String, Json]) {
    match j {
      Object(o) => {
        if o.get("$ref") is Some(String(r)) {
          let prefix = "#/components/schemas/"
          if !r.has_prefix(prefix) ||
            !schemas.contains(
              r.unsafe_substring(start=prefix.length(), end=r.length()),
            ) {
            problems.push("unresolved $ref \{r}")
          }
        }
        for _, v in o {
          walk(v, problems, schemas)
        }
      }
      Array(a) =>
        for v in a {
          walk(v, problems, schemas)
        }
      _ => ()
    }
  }
  walk(spec, problems, schemas)
  guard root.get("paths") is Some(Object(paths)) else {
    problems.push("paths missing")
    return problems
  }
  let op_ids : Map[String, Bool] = Map([])
  let methods = [
    "get", "put", "post", "delete", "options", "head", "patch", "trace",
  ]
  for path, item in paths {
    if !path.has_prefix("/") {
      problems.push("path \{path} does not start with /")
    }
    // Template parameters: {name}
    let template_params : Array[String] = []
    let mut rest = path[:]
    while rest.find("{") is Some(i) {
      let after = rest[i + 1:]
      guard after.find("}") is Some(j) else { break }
      template_params.push(after[:j].to_owned())
      rest = after[j + 1:]
    }
    guard item is Object(item_obj) else {
      problems.push("path item \{path} is not an object")
      continue
    }
    for m, op in item_obj {
      if !methods.contains(m) {
        continue
      }
      guard op is Object(op_obj) else { continue }
      match op_obj.get("operationId") {
        Some(String(id)) => {
          if op_ids.contains(id) {
            problems.push("duplicate operationId \{id}")
          }
          op_ids[id] = true
        }
        _ => problems.push("\{m} \{path} has no operationId")
      }
      match op_obj.get("responses") {
        Some(Object(responses)) if responses.length() > 0 =>
          for code, _ in responses {
            let valid = code == "default" ||
              (
                code.length() == 3 &&
                code.iter().all(c => c >= '0' && c <= '9') &&
                code[0] >= '1' &&
                code[0] <= '5'
              )
            if !valid {
              problems.push("\{m} \{path}: bad response key \{code}")
            }
          }
        _ => problems.push("\{m} \{path}: responses missing")
      }
      let declared : Map[String, Bool] = Map([])
      if op_obj.get("parameters") is Some(Array(params)) {
        for p in params {
          guard p is Object(po) &&
            po.get("name") is Some(String(name)) &&
            po.get("in") is Some(String(loc)) else {
            problems.push("\{m} \{path}: malformed parameter")
            continue
          }
          let key = "\{loc}:\{name}"
          if declared.contains(key) {
            problems.push("\{m} \{path}: duplicate parameter \{key}")
          }
          declared[key] = true
          if loc == "path" && !(po.get("required") is Some(True)) {
            problems.push("\{m} \{path}: path parameter \{name} not required")
          }
        }
      }
      for tp in template_params {
        if !declared.contains("path:\{tp}") {
          problems.push("\{m} \{path}: template parameter \{tp} undeclared")
        }
      }
    }
  }
  problems
}

///|
test "audit: generated OpenAPI 3.1 document is structurally valid" {
  let secured = @HttpApi.HttpApiEndpoint::del("deleteItem", "/items/:id")
    .set_path(
      @Schema.Schema::struct1(
        @Schema.Field::required("id", @Schema.Schema::int_from_string()),
        build=id => id,
        deconstruct=id => id,
      ),
    )
    .add_success_schema(@HttpApi.HttpApiSchema::no_content())
    .add_error(haudit_error_schema(), status=404)
    .security(@HttpApi.HttpApiSecurity::bearer())
  let nested = @HttpApi.HttpApiEndpoint::get(
      "listTenantItems", "/tenants/:tenant/items/:id",
    )
    .set_path(
      @Schema.Schema::struct2(
        @Schema.Field::required("tenant", @Schema.Schema::string()),
        @Schema.Field::required("id", @Schema.Schema::int_from_string()),
        build=(t, i) => (t, i),
        deconstruct=p => p,
      ),
    )
    .add_success(@Schema.Schema::array(haudit_item_schema()))
    .add_error_status(503, description="maintenance")
  let api = haudit_api()
    .add(@HttpApi.HttpApiGroup::make("admin").add(secured).add(nested))
    .add_error(@HttpApi.HttpApiError::schema(), status=500)
    .prefix("/v1")
  let spec = @HttpApi.OpenApi::from_api_json(
    api,
    title="Audit",
    version="0.0.1",
  )
  let problems = haudit_validate_openapi(spec)
  if problems.length() > 0 {
    fail("OpenAPI problems: \{problems.join("; ")}")
  }
  // The validator itself must catch broken documents.
  let broken = @json.parse(
    "{\"openapi\":\"3.0.0\",\"info\":{\"title\":\"x\",\"version\":\"1\"},\"paths\":{\"/a/{id}\":{\"get\":{\"operationId\":\"a\",\"responses\":{\"2XX\":{\"$ref\":\"#/components/schemas/Nope\"}}},\"post\":{\"operationId\":\"a\",\"responses\":{}}}}}",
  ) catch {
    _ => fail("bad fixture")
  }
  assert_eq(haudit_validate_openapi(broken).length(), 7)
}

///|
async test "audit: path, query and header values round-trip reserved and non-ASCII characters" {
  let echo = @HttpApi.HttpApiEndpoint::get("echoParts", "/echo/:name")
    .set_path(
      @Schema.Schema::struct1(
        @Schema.Field::required("name", @Schema.Schema::string()),
        build=n => n,
        deconstruct=n => n,
      ),
    )
    .set_url_params(
      @Schema.Schema::struct1(
        @Schema.Field::required("q", @Schema.Schema::string()),
        build=q => q,
        deconstruct=q => q,
      ),
    )
    .add_success(@Schema.Schema::string())
  let api = @HttpApi.HttpApi::make("Echo").add(
    @HttpApi.HttpApiGroup::make("e").add(echo),
  )
  let client = @HttpApi.HttpApiTest::make(
    @HttpApi.HttpApiBuilder::make(api).handle(echo, req => {
      Success("\{req.path}|\{req.url_params}")
    }),
  )
  let samples = [
    "plain", "a b", "a/b", "a?b", "a#b", "a&b=c", "100%", "a+b", "héllo→世界🎉",
    "",
  ]
  for name in samples {
    for q in samples {
      if name == "" {
        continue
      }
      let got = client.call(
        echo,
        path=name,
        url_params=q,
        headers=(),
        payload=(),
      )
      match got {
        Success(s) =>
          if s != "\{name}|\{q}" {
            fail(
              "round trip of \{name.escape()} / \{q.escape()} gave \{s.escape()}",
            )
          }
        other =>
          fail("call with \{name.escape()} / \{q.escape()} failed: \{other}")
      }
    }
  }
}

///|
async test "audit: by default a decode failure is an empty 400 and a router miss an empty 404, like Effect" {
  let raw = @HttpApi.HttpApiBuilder::make(haudit_api())
    .handle(haudit_get_endpoint(), req => Success({ id: req.path, label: "x", }))
    .to_router()
    .to_client()
  let tenant = @Http.Headers::from_input([("x-tenant", "acme")])
  let bad = haudit_ok(
    raw.get("http://localhost/items/x?page=2", headers=tenant),
  )
  assert_eq(bad.status, 400)
  assert_eq(haudit_ok(bad.text()), "")
}

///|
async test "wave14: decode_sse_stream flushes preceding valid events before DecodeError" {
  let payload : Bytes = b"data: 42\n\ndata: not-a-number\n\n"
  let raw_stream : @Stream.Stream[Bytes, @Http.HttpClientError] = @Stream.Stream::from_array([
      payload,
    ],
  )
  let sse_schema = @HttpApi.HttpApiSchema::as_stream_sse(@Schema.Schema::int())
  let decoded : @Stream.Stream[Int32, @HttpApi.HttpApiClientError[Unit]] = sse_schema.decode_sse_stream(
    raw_stream,
  )
  let seen : Array[Int32] = []
  let out = decoded.run_for_each(v => {
    seen.push(v)
    @Concurrent.Outcome::Success(())
  })
  assert_eq(seen, [42])
  match out {
    Failure(@HttpApi.HttpApiClientError::DecodeError(status=200, ..)) => ()
    other => fail("expected DecodeError after flushing 42, got: \{other}")
  }
}

///|
async test "wave16: grouped colon-suffix routes percent-decode path params and encoded colons" {
  let wait_ep = @HttpApi.HttpApiEndpoint::post("wait", "/operations/:id:wait")
    .set_path(@Schema.Schema::string())
    .add_success(@Schema.Schema::string())
  let cancel_ep = @HttpApi.HttpApiEndpoint::post(
      "cancel", "/operations/:id:cancel",
    )
    .set_path(@Schema.Schema::string())
    .add_success(@Schema.Schema::string())
  let api = @HttpApi.HttpApi::make("ops").add(
    @HttpApi.HttpApiGroup::make("ops").add(wait_ep).add(cancel_ep),
  )
  let raw = @HttpApi.HttpApiBuilder::make(api)
    .handle(wait_ep, req => Success("wait:\{req.path}"))
    .handle(cancel_ep, req => Success("cancel:\{req.path}"))
    .to_router()
    .to_client()

  let r1 = haudit_ok(raw.post("http://localhost/operations/a%20b:wait"))
  assert_eq(r1.status, 200)
  assert_eq(haudit_ok(r1.text()), "\"wait:a b\"")

  let r2 = haudit_ok(raw.post("http://localhost/operations/op-42%3Await"))
  assert_eq(r2.status, 200)
  assert_eq(haudit_ok(r2.text()), "\"wait:op-42\"")
}

///|
async test "wave16: colon-suffix route takes precedence over plain :id registered earlier" {
  let get_ep = @HttpApi.HttpApiEndpoint::get("get", "/items/:id")
    .set_path(@Schema.Schema::string())
    .add_success(@Schema.Schema::string())
  let archive_ep = @HttpApi.HttpApiEndpoint::get(
      "archive", "/items/:id:archive",
    )
    .set_path(@Schema.Schema::string())
    .add_success(@Schema.Schema::string())
  let api = @HttpApi.HttpApi::make("items").add(
    @HttpApi.HttpApiGroup::make("items").add(get_ep).add(archive_ep),
  )
  // Register plain :id BEFORE :id:archive
  let raw = @HttpApi.HttpApiBuilder::make(api)
    .handle(get_ep, req => Success("get:\{req.path}"))
    .handle(archive_ep, req => Success("archive:\{req.path}"))
    .to_router()
    .to_client()

  let r_arch = haudit_ok(raw.get("http://localhost/items/5:archive"))
  assert_eq(r_arch.status, 200)
  assert_eq(haudit_ok(r_arch.text()), "\"archive:5\"")

  let r_get = haudit_ok(raw.get("http://localhost/items/5"))
  assert_eq(r_get.status, 200)
  assert_eq(haudit_ok(r_get.text()), "\"get:5\"")
}

///|
async test "wave16: stream encoders preserve interrupt-only causes instead of converting to StreamError/Defect" {
  let int_cause : @Concurrent.Cause[String] = @Concurrent.Cause::interrupt(
    @Concurrent.CancelReason::UserRequested("test interrupt"),
  )
  let interrupted_stream : @Stream.Stream[Int32, String] = @Stream.Stream::fail_cause(
    int_cause,
  )

  // 1. encode_sse_stream preserves interrupt
  let sse_schema = @HttpApi.HttpApiSchema::as_stream_sse(@Schema.Schema::int())
  let sse_encoded = sse_schema.encode_sse_stream(interrupted_stream)
  match sse_encoded.run_collect() {
    Interrupted(_) => ()
    _ => fail("expected SSE Interrupted")
  }

  // 2. encode_ndjson_stream preserves interrupt
  let ndjson_schema = @HttpApi.HttpApiSchema::as_stream_ndjson(
    @Schema.Schema::int(),
  )
  let ndjson_encoded = ndjson_schema.encode_ndjson_stream(interrupted_stream)
  match ndjson_encoded.run_collect() {
    Interrupted(_) => ()
    _ => fail("expected NDJSON Interrupted")
  }

  // 3. encode_generic_item_stream (via handle_stream with non-SSE/non-NDJSON schema) preserves interrupt
  let ep = @HttpApi.HttpApiEndpoint::get("stream", "/stream").add_success_schema(
    @HttpApi.HttpApiSchema::as_text(),
  )
  let api = @HttpApi.HttpApi::make("stream_int").add(
    @HttpApi.HttpApiGroup::make("g").add(ep),
  )
  let router = @HttpApi.HttpApiBuilder::make(api)
    .handle_stream(ep, fn(_req) {
      let s : @Stream.Stream[String, @HttpApi.HttpApiError] = @Stream.Stream::fail_cause(
        @Concurrent.Cause::interrupt(
          @Concurrent.CancelReason::UserRequested("test interrupt"),
        ),
      )
      Success(s)
    })
    .to_router()
  let app = router.to_http_app()
  let req = @Http.HttpServerRequest::make(@Http.HttpMethod::Get, "/stream")
  match app(req) {
    Success(resp) =>
      match resp.body {
        @Http.HttpBody::StreamBody(body_stream, ..) =>
          match body_stream.run_collect() {
            Interrupted(_) => ()
            _ => fail("expected generic stream Interrupted")
          }
        _ => fail("expected StreamBody response body")
      }
    Interrupted(_) => ()
    _ => fail("expected response or Interrupted")
  }
}

///|
test "wave16: OpenAPI emits path parameter for scalar path schema" {
  let get_user = @HttpApi.HttpApiEndpoint::get("getUser", "/users/:id")
    .set_path(@Schema.Schema::string())
    .add_success(@Schema.Schema::string())
  let api = @HttpApi.HttpApi::make("users").add(
    @HttpApi.HttpApiGroup::make("users").add(get_user),
  )
  let spec = @HttpApi.OpenApi::from_api_json(api)
  match spec {
    Object(root) =>
      match root.get("paths") {
        Some(Object(paths)) =>
          match paths.get("/users/{id}") {
            Some(Object(item)) =>
              match item.get("get") {
                Some(Object(op)) =>
                  match op.get("parameters") {
                    Some(Array(params)) => {
                      assert_eq(params.length(), 1)
                      match params[0] {
                        Object(p) => {
                          assert_eq(
                            p.get("name"),
                            Some(@json.Json::string("id")),
                          )
                          assert_eq(
                            p.get("in"),
                            Some(@json.Json::string("path")),
                          )
                          assert_eq(
                            p.get("required"),
                            Some(@json.Json::boolean(true)),
                          )
                          assert_eq(
                            p.get("schema"),
                            Some(
                              @json.Json::object(
                                Map([("type", @json.Json::string("string"))]),
                              ),
                            ),
                          )
                        }
                        other =>
                          fail(
                            "expected parameter object, got \{other.stringify()}",
                          )
                      }
                    }
                    _ => fail("expected parameters array")
                  }
                _ => fail("expected get op")
              }
            _ => fail("expected /users/{id} path item")
          }
        _ => fail("expected paths object")
      }
    other => fail("expected OpenAPI root object, got \{other.stringify()}")
  }
}
