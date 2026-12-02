///|
#derive(Eq, @debug.Debug)
struct LiveOrderQuery {
  currency : String?
  verbose : Bool?
}

///|
#derive(Eq, @debug.Debug)
struct LiveOrderReqHeaders {
  x_tenant : String
}

///|
#derive(Eq, @debug.Debug)
struct LiveCreateOrderBody {
  item : String
  qty : Int32
}

///|
#derive(Eq, @debug.Debug)
struct LiveOrderResult {
  order_id : Int32
  tenant : String
  item : String
  qty : Int32
  currency : String
}

///|
#derive(Eq, @debug.Debug)
struct LiveOrderRespHeaders {
  x_trace : String
  x_version : String?
}

///|
#derive(Eq, @debug.Debug)
struct LiveStreamEvent {
  seq : Int32
  msg : String
}

///|
#derive(Eq, @debug.Debug)
struct LiveUploadMeta {
  title : String
  count : Int32
}

///|
fn live_order_path_schema() -> @Schema.Schema[Int32] {
  @Schema.Schema::struct1(
    @Schema.Field::required("id", @Schema.Schema::int_from_string()),
    build=id => id,
    deconstruct=id => id,
  )
}

///|
fn live_order_query_schema() -> @Schema.Schema[LiveOrderQuery] {
  @Schema.Schema::struct2(
    @Schema.Field::optional("currency", @Schema.Schema::string()),
    @Schema.Field::optional("verbose", @Schema.Schema::bool_from_string()),
    build=(currency, verbose) => { currency, verbose, },
    deconstruct=q => (q.currency, q.verbose),
  )
}

///|
fn live_order_req_headers_schema() -> @Schema.Schema[LiveOrderReqHeaders] {
  @Schema.Schema::struct1(
    @Schema.Field::required(
      "x-tenant",
      @Schema.Schema::string().check(@Schema.is_non_empty()),
    ),
    build=x_tenant => { x_tenant, },
    deconstruct=h => h.x_tenant,
  )
}

///|
fn live_create_order_body_schema() -> @Schema.Schema[LiveCreateOrderBody] {
  @Schema.Schema::struct2(
    @Schema.Field::required(
      "item",
      @Schema.Schema::string().check(@Schema.is_non_empty()),
    ),
    @Schema.Field::required("qty", @Schema.Schema::int()),
    build=(item, qty) => { item, qty, },
    deconstruct=b => (b.item, b.qty),
  )
}

///|
fn live_order_result_schema() -> @Schema.Schema[LiveOrderResult] {
  @Schema.Schema::struct5(
    @Schema.Field::required("order_id", @Schema.Schema::int()),
    @Schema.Field::required("tenant", @Schema.Schema::string()),
    @Schema.Field::required("item", @Schema.Schema::string()),
    @Schema.Field::required("qty", @Schema.Schema::int()),
    @Schema.Field::required("currency", @Schema.Schema::string()),
    build=(order_id, tenant, item, qty, currency) => {
      order_id,
      tenant,
      item,
      qty,
      currency,
    },
    deconstruct=r => (r.order_id, r.tenant, r.item, r.qty, r.currency),
  )
}

///|
fn live_order_resp_headers_schema() -> @Schema.Schema[LiveOrderRespHeaders] {
  @Schema.Schema::struct2(
    @Schema.Field::required("x-trace", @Schema.Schema::string()),
    @Schema.Field::optional("x-version", @Schema.Schema::string()),
    build=(x_trace, x_version) => { x_trace, x_version, },
    deconstruct=h => (h.x_trace, h.x_version),
  )
}

///|
fn live_stream_event_schema() -> @Schema.Schema[LiveStreamEvent] {
  @Schema.Schema::struct2(
    @Schema.Field::required("seq", @Schema.Schema::int()),
    @Schema.Field::required("msg", @Schema.Schema::string()),
    build=(seq, msg) => { seq, msg, },
    deconstruct=e => (e.seq, e.msg),
  )
}

///|
fn live_upload_meta_schema() -> @Schema.Schema[LiveUploadMeta] {
  @Schema.Schema::struct2(
    @Schema.Field::required("title", @Schema.Schema::string()),
    @Schema.Field::required("count", @Schema.Schema::int_from_string()),
    build=(title, count) => { title, count, },
    deconstruct=m => (m.title, m.count),
  )
}

///|
async test "HttpApi/live loopback: path+query+headers+JSON+WithHeaders, typed errors, multipart, NDJSON & SSE" {
  let bearer = @HttpApi.HttpApiSecurity::bearer(name="apiBearer")
  let order_success_schema = @HttpApi.HttpApiSchema::as_json(
    live_order_result_schema(),
    status=201,
  ).with_typed_headers(live_order_resp_headers_schema())

  // 1. Full typed endpoint: path + query + headers + JSON payload + WithHeaders + status errors
  let create_order_ep = @HttpApi.HttpApiEndpoint::post(
      "createOrder", "/orders/:id",
    )
    .set_path(live_order_path_schema())
    .set_url_params(live_order_query_schema())
    .set_headers(live_order_req_headers_schema())
    .set_payload(live_create_order_body_schema())
    .add_success_schema(order_success_schema)
    .add_error_for_status(@HttpApi.HttpApiError::schema(), status=400, status_of=fn(
      e,
    ) {
      e.status()
    })
    .add_error_for_status(@HttpApi.HttpApiError::schema(), status=401, status_of=fn(
      e,
    ) {
      e.status()
    })
    .add_error_for_status(@HttpApi.HttpApiError::schema(), status=404, status_of=fn(
      e,
    ) {
      e.status()
    })
    .add_error_for_status(@HttpApi.HttpApiError::schema(), status=422, status_of=fn(
      e,
    ) {
      e.status()
    })
    .security(bearer, verify=fn(cred, _req) {
      match cred.as_token() {
        Some(tok) if tok.value() == "secret-live-token" =>
          Success(@Layer.Context::empty())
        _ =>
          Failure(@HttpApi.HttpApiError::unauthorized(message="invalid token"))
      }
    })

  // 2. Multipart upload endpoints (FormData binary upload + typed multipart struct)
  let upload_form_ep = @HttpApi.HttpApiEndpoint::post(
      "uploadForm", "/uploads/form",
    )
    .set_payload_schema(@HttpApi.HttpApiSchema::as_multipart_form_data())
    .add_success_schema(@HttpApi.HttpApiSchema::as_multipart_form_data())
  let upload_meta_ep = @HttpApi.HttpApiEndpoint::post(
      "uploadMeta", "/uploads/meta",
    )
    .set_payload_schema(
      @HttpApi.HttpApiSchema::as_multipart(live_upload_meta_schema()),
    )
    .add_success(@Schema.Schema::string())

  // 3. Streaming NDJSON and SSE endpoints
  let ndjson_ep = @HttpApi.HttpApiEndpoint::get(
    "eventsNdjson", "/events.ndjson",
  ).add_success_schema(
    @HttpApi.HttpApiSchema::as_stream_ndjson(live_stream_event_schema()),
  )
  let sse_ep = @HttpApi.HttpApiEndpoint::get("eventsSse", "/events.sse").add_success_schema(
    @HttpApi.HttpApiSchema::as_stream_sse(live_stream_event_schema()),
  )

  let api = @HttpApi.HttpApi::make("LiveOrdersApi")
    .add(@HttpApi.HttpApiGroup::make("orders").add(create_order_ep))
    .add(
      @HttpApi.HttpApiGroup::make("uploads")
      .add(upload_form_ep)
      .add(upload_meta_ep),
    )
    .add(@HttpApi.HttpApiGroup::make("streams").add(ndjson_ep).add(sse_ep))

  let builder = @HttpApi.HttpApiBuilder::make(api)
    .handle(create_order_ep, fn(req) {
      if req.path == 404 {
        return Failure(
          @HttpApi.HttpApiError::not_found(message="order 404 not found"),
        )
      }
      if req.payload.qty <= 0 {
        return Failure(
          @HttpApi.HttpApiError::bad_request(message="qty must be positive"),
        )
      }
      if req.payload.qty > 1000 {
        return Failure(
          @HttpApi.HttpApiError::unprocessable_entity(
            message="qty exceeds limit",
          ),
        )
      }
      let currency = req.url_params.currency.unwrap_or("USD")
      let version : String? = if req.url_params.verbose == Some(true) {
        Some("v2")
      } else {
        None
      }
      Success(
        @HttpApi.HttpApiSchema::with_headers_value(
          {
            order_id: req.path,
            tenant: req.headers.x_tenant,
            item: req.payload.item,
            qty: req.payload.qty,
            currency,
          },
          { x_trace: "tr-\{req.path}", x_version: version, },
        ),
      )
    })
    .handle(upload_form_ep, fn(req) { Success(req.payload) })
    .handle(upload_meta_ep, fn(req) {
      Success("\{req.payload.title}#\{req.payload.count}")
    })
    .handle_stream(ndjson_ep, fn(_req) {
      let xs : Array[LiveStreamEvent] = [
        { seq: 1, msg: "nd-one", },
        { seq: 2, msg: "nd-two", },
        { seq: 3, msg: "nd-three", },
      ]
      Success(@Stream.Stream::from_array(xs[:]))
    })
    .handle_stream(sse_ep, fn(_req) {
      let xs : Array[LiveStreamEvent] = [
        { seq: 10, msg: "sse-alpha", },
        { seq: 20, msg: "sse-beta", },
      ]
      Success(@Stream.Stream::from_array(xs[:]))
    })

  let server_outcome = @Http.HttpServer::with_live(
    builder.to_router().to_http_app(),
    host="127.0.0.1",
    port=0,
    async fn(addr) {
      let base_url = addr.url()
      let live_http = @Http.HttpClient::live()
      let authed_client = @HttpApi.HttpApiClient::make(
        api,
        live_http,
        base_url~,
      ).with_bearer_token("secret-live-token")
      let unauthed_client = @HttpApi.HttpApiClient::make(
        api,
        live_http,
        base_url~,
      )

      // A. Success path: path + query + headers + JSON body + WithHeaders response
      let ok = expect_success(
        authed_client.call(
          create_order_ep,
          path=42,
          url_params={ currency: Some("EUR"), verbose: Some(true), },
          headers={ x_tenant: "acme", },
          payload={ item: "widget", qty: 5, },
        ),
      )
      assert_eq(ok, {
        body: {
          order_id: 42,
          tenant: "acme",
          item: "widget",
          qty: 5,
          currency: "EUR",
        },
        headers: { x_trace: "tr-42", x_version: Some("v2"), },
      })

      // B. Typed 401 Unauthorized error (missing bearer token)
      let err401 = expect_failure(
        unauthed_client.call(
          create_order_ep,
          path=42,
          url_params={ currency: None, verbose: None, },
          headers={ x_tenant: "acme", },
          payload={ item: "widget", qty: 1, },
        ),
      )
      assert_eq(err401.status(), Some(401))
      assert_true(err401 is ApiError(status=401, ..))

      // C. Typed 400 BadRequest error
      let err400 = expect_failure(
        authed_client.call(
          create_order_ep,
          path=7,
          url_params={ currency: None, verbose: None, },
          headers={ x_tenant: "acme", },
          payload={ item: "widget", qty: 0, },
        ),
      )
      assert_eq(err400.status(), Some(400))
      assert_true(
        err400 is ApiError(status=400, error=BadRequest("qty must be positive")),
      )

      // D. Typed 404 NotFound error
      let err404 = expect_failure(
        authed_client.call(
          create_order_ep,
          path=404,
          url_params={ currency: None, verbose: None, },
          headers={ x_tenant: "acme", },
          payload={ item: "widget", qty: 1, },
        ),
      )
      assert_eq(err404.status(), Some(404))
      assert_true(
        err404 is ApiError(status=404, error=NotFound("order 404 not found")),
      )

      // E. Typed 422 UnprocessableEntity error
      let err422 = expect_failure(
        authed_client.call(
          create_order_ep,
          path=7,
          url_params={ currency: None, verbose: None, },
          headers={ x_tenant: "acme", },
          payload={ item: "widget", qty: 9999, },
        ),
      )
      assert_eq(err422.status(), Some(422))
      assert_true(
        err422
        is ApiError(status=422, error=UnprocessableEntity("qty exceeds limit")),
      )

      // F. Server-side DecodeError on invalid JSON payload (400 DecodeError)
      let bad_json_resp = expect_success(
        live_http.execute(
          @Http.HttpClientRequest::post("\{base_url}/orders/10")
          .set_header("authorization", "Bearer secret-live-token")
          .set_header("x-tenant", "acme")
          .body_json({ "item": "", "qty": "not-a-number" }),
        ),
      )
      assert_eq(bad_json_resp.status, 400)
      let bad_decode = expect_failure(
        @HttpApi.HttpApiClient::decode_response(create_order_ep, bad_json_resp),
      )
      assert_true(
        bad_decode
        is (DecodeError(status=400, ..)
        | ApiError(status=400, error=DecodeError(_))),
      )

      // F. Live multipart uploads (both typed struct and binary FormData)
      let meta_out = expect_success(
        authed_client.call_with_payload(upload_meta_ep, {
          title: "live-pack",
          count: 9,
        }),
      )
      assert_eq(meta_out, "live-pack#9")

      let form = @Http.FormData::empty()
        .append_field("author", "bob")
        .append_file(
          "blob",
          "hello.bin",
          b"\x01\x02\x03\xFE\xFF",
          content_type="application/octet-stream",
        )
      let form_echo = expect_success(
        authed_client.call_with_payload(upload_form_ep, form),
      )
      assert_eq(form_echo.entries.length(), 2)
      assert_eq(
        form_echo.entries[0],
        @Http.FormDataEntry::TextField(
          name="author",
          value="bob",
          content_type=Some("text/plain"),
        ),
      )
      assert_eq(
        form_echo.entries[1],
        @Http.FormDataEntry::FileField(
          name="blob",
          filename="hello.bin",
          content_type="application/octet-stream",
          data=b"\x01\x02\x03\xFE\xFF",
        ),
      )

      // G. Live streaming NDJSON endpoint (scoped live stream)
      let nd_scope = @Async.AsyncScope::new()
      let nd_stream = expect_success(
        authed_client.call_stream_empty(ndjson_ep, scope=nd_scope),
      )
      let nd_items = expect_success(nd_stream.run_collect())
      let _ = nd_scope.close_sequential(Succeeded, 2000)
      assert_eq(nd_items, [
        { seq: 1, msg: "nd-one", },
        { seq: 2, msg: "nd-two", },
        { seq: 3, msg: "nd-three", },
      ])

      // H. Live streaming SSE endpoint (scoped live stream)
      let sse_scope = @Async.AsyncScope::new()
      let sse_stream = expect_success(
        authed_client.call_stream_empty(sse_ep, scope=sse_scope),
      )
      let sse_items = expect_success(sse_stream.run_collect())
      let _ = sse_scope.close_sequential(Succeeded, 2000)
      assert_eq(sse_items, [
        { seq: 10, msg: "sse-alpha", },
        { seq: 20, msg: "sse-beta", },
      ])

      Success(())
    },
  )
  match server_outcome {
    Success(_) => ()
    other => fail("server_outcome failed: \{@debug.to_string(other)}")
  }
}
