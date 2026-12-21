///|
// Differential oracle test for Mcp against live Effect 4.2.0:
//   - McpServer.layerHttp admission, protocol negotiation, sessions, DELETE
//   - JSON-RPC methods over Streamable HTTP (tools, resources, templates,
//     prompts, completions, logging, ping, errors)
//   - End-to-end McpClient <-> McpServer over HTTP
//   - McpClient SSE (text/event-stream) response decoding
// Fixture: scripts/oracle/suites/mcp.mjs (49 cases).

///|
fn omcp_str(o : Map[String, Json], key : String) -> String raise {
  guard o.get(key) is Some(String(s)) else {
    fail("mcp oracle: missing string \{key}")
  }
  s
}

///|
fn omcp_opt_str(o : Map[String, Json], key : String) -> String? {
  match o.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn omcp_bool(o : Map[String, Json], key : String, default : Bool) -> Bool {
  match o.get(key) {
    Some(True) => true
    Some(False) => false
    _ => default
  }
}

///|
fn omcp_make_server() -> @Mcp.McpServer raise {
  let server = @Mcp.McpServer::make(name="oracle-mcp", version="1.0.0", protocols=[
    @Mcp.ProtocolVersion::v2025_11_25(),
    @Mcp.ProtocolVersion::v2025_06_18(),
    @Mcp.ProtocolVersion::v2025_03_26(),
    @Mcp.ProtocolVersion::v2024_11_05(),
  ])
  let add_params = @Schema.Schema::struct2(
    @Schema.Field::required("a", @Schema.Schema::number()),
    @Schema.Field::required("b", @Schema.Schema::number()),
    build=(a, b) => (a, b),
    deconstruct=pair => pair,
  )
  server.register_tool(
    @Mcp.McpTool::make(
      "add",
      description="Add two numbers",
      parameters=add_params,
      success=@Schema.Schema::number(),
      handler=(pair, _) => pair.0 + pair.1,
    ),
  )
  let echo_params = @Schema.Schema::struct1(
    @Schema.Field::required("text", @Schema.Schema::string()),
    build=text => text,
    deconstruct=text => text,
  )
  server.register_tool(
    @Mcp.McpTool::make(
      "echo",
      description="Echo text",
      parameters=echo_params,
      success=@Schema.Schema::string(),
      handler=(text, _) => text,
    ),
  )
  let fail_params = @Schema.Schema::struct1(
    @Schema.Field::required("msg", @Schema.Schema::string()),
    build=msg => msg,
    deconstruct=msg => msg,
  )
  server.register_tool(
    @Mcp.McpTool::make(
      "fail_tool",
      description="Always fails",
      parameters=fail_params,
      success=@Schema.Schema::string(),
      handler=(msg, _) => {
        raise @Mcp.McpToolFailure(
          message="boom:\{msg}",
          payload=Some(Json::string("boom:\{msg}")),
        )
      },
    ),
  )
  server.register_resource(
    @Mcp.Resource::make(
      "memo://greeting",
      "greeting",
      description="A greeting memo",
      mime_type="text/plain",
      annotations=@Mcp.Annotations::make(),
    ),
    content=_ => ResourceText("hello from resource"),
  )
  server.register_resource(
    @Mcp.Resource::make(
      "memo://blob",
      "blob",
      description="A binary memo",
      mime_type="application/octet-stream",
      annotations=@Mcp.Annotations::make(),
    ),
    content=_ => ResourceBytes(b"\x01\x02\x03\x04"),
  )
  server.register_resource_template(
    @Mcp.ResourceTemplate::make(
      "memo://items/{id}",
      "item",
      description="Item by id",
      mime_type="text/plain",
    ),
    content=(_, params, _) => {
      let id = params.get("id").unwrap_or("")
      ResourceText("item:\{id}")
    },
    completions=[
      (
        "id",
        (prefix, _) => ["10", "11", "20"].filter(x => x.has_prefix(prefix)),
      ),
    ],
  )
  server.register_prompt(
    {
      name: "greet",
      title: None,
      description: Some("Greet someone"),
      arguments: Some([@Mcp.PromptArgument::make("name", required=true)]),
      icons: None,
      meta: None,
    },
    content=(args, _) => {
      let name = args.get("name").unwrap_or("")
      PromptText("Hello, \{name}!")
    },
    completions=[
      (
        "name",
        (prefix, _) => ["Alice", "Ada", "Bob"].filter(x => x.has_prefix(prefix)),
      ),
    ],
  )
  server
}

///|
fn omcp_parse_headers(
  input : Map[String, Json],
  session : String?,
) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  if input.get("headers") is Some(Object(hm)) {
    for k, v in hm {
      if v is String(s) {
        out.push((k, s))
      }
    }
  }
  if session is Some(sid) {
    out.push(("mcp-session-id", sid))
  }
  out
}

///|
async fn omcp_send(
  client : @Http.HttpClient,
  method_name : String,
  headers : ArrayView[(String, String)],
  body : String?,
) -> @Http.HttpClientResponse {
  let h = @Http.Headers::from_input(headers)
  let verb : @Http.HttpMethod = match method_name {
    "GET" => Get
    "HEAD" => Head
    "PUT" => Put
    "PATCH" => Patch
    "OPTIONS" => Options
    "DELETE" => Delete
    _ => Post
  }
  let req = @Http.HttpClientRequest::make(
    verb,
    "http://mcp.test/mcp",
    headers=h,
  )
  let req = match body {
    Some(text) =>
      req.body_text(
        text,
        content_type=h.get("content-type").unwrap_or("text/plain"),
      )
    None => req
  }
  match client.execute(req) {
    Success(r) => r
    _ => fail("mcp oracle: http execute failed")
  }
}

///|
async fn omcp_resp_text(resp : @Http.HttpClientResponse) -> String {
  match resp.text() {
    Success(t) => t
    _ => fail("mcp oracle: http resp text failed")
  }
}

///|
fn omcp_extract_error_code(text : String) -> Json {
  if text.length() == 0 {
    return Json::null()
  }
  let parsed = @json.parse(text) catch { _ => return Json::null() }
  if parsed is Object(m) &&
    m.get("error") is Some(Object(e)) &&
    e.get("code") is Some(code) {
    code
  } else {
    Json::null()
  }
}

///|
async fn omcp_run_http_step(input : Json) -> Json {
  guard input is Object(o) else { fail("mcp oracle: http_step expects object") }
  let allow_term = omcp_bool(o, "allowSessionTermination", true)
  let method_name = omcp_str(o, "method")
  let body = omcp_opt_str(o, "body")
  let use_session = omcp_bool(o, "useSession", false)
  let mut out = Json::null()
  @async.with_task_group(tg => {
    let server = omcp_make_server()
    let client = server
      .http_router(
        tg,
        allowed_origins=["http://allowed.test"],
        allow_session_termination=allow_term,
        session_id_generator=() => "session-1",
      )
      .to_client()
    let sid : String? = if use_session {
      let init_res = omcp_send(
        client,
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("origin", "http://allowed.test"),
        ],
        Some(
          "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"oracle-client\",\"version\":\"1.0.0\"}}}",
        ),
      )
      init_res.headers.get("mcp-session-id")
    } else {
      None
    }
    let headers = omcp_parse_headers(o, sid)
    let res = omcp_send(client, method_name, headers, body)
    let text = omcp_resp_text(res)
    let m : Map[String, Json] = Map([])
    m["status"] = Json::number(res.status.to_double())
    m["contentType"] = match res.headers.get("content-type") {
      Some(ct) => Json::string(ct)
      None => Json::null()
    }
    m["hasSessionId"] = Json::boolean(
      res.headers.get("mcp-session-id") is Some(_),
    )
    m["allow"] = match res.headers.get("allow") {
      Some(a) => Json::string(a)
      None => Json::null()
    }
    m["errorCode"] = omcp_extract_error_code(text)
    out = Json::object(m)
  })
  out
}

///|
async fn omcp_run_http_init(input : Json) -> Json {
  guard input is Object(o) else { fail("mcp oracle: http_init expects object") }
  let ver = omcp_str(o, "protocolVersion")
  let mut out = Json::null()
  @async.with_task_group(tg => {
    let server = omcp_make_server()
    let client = server
      .http_router(
        tg,
        allowed_origins=["http://allowed.test"],
        allow_session_termination=true,
        session_id_generator=() => "session-1",
      )
      .to_client()
    let body = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"\{ver}\",\"capabilities\":{},\"clientInfo\":{\"name\":\"oracle-client\",\"version\":\"1.0.0\"}}}"
    let res = omcp_send(
      client,
      "POST",
      [
        ("content-type", "application/json"),
        ("accept", "application/json, text/event-stream"),
        ("origin", "http://allowed.test"),
      ],
      Some(body),
    )
    let text = omcp_resp_text(res)
    let parsed = @json.parse(text) catch { _ => Json::null() }
    let m : Map[String, Json] = Map([])
    m["status"] = Json::number(res.status.to_double())
    m["hasSessionId"] = Json::boolean(
      res.headers.get("mcp-session-id") is Some(_),
    )
    if parsed is Object(pm) && pm.get("result") is Some(Object(rm)) {
      m["negotiatedVersion"] = rm.get("protocolVersion").unwrap_or(Json::null())
      m["serverInfo"] = rm.get("serverInfo").unwrap_or(Json::null())
      m["errorCode"] = Json::null()
    } else {
      m["negotiatedVersion"] = Json::null()
      m["serverInfo"] = Json::null()
      m["errorCode"] = omcp_extract_error_code(text)
    }
    out = Json::object(m)
  })
  out
}

///|
async fn omcp_run_http_session_delete(input : Json) -> Json {
  guard input is Object(o) else {
    fail("mcp oracle: http_session_delete expects object")
  }
  let allow_term = omcp_bool(o, "allowSessionTermination", true)
  let mut out = Json::null()
  @async.with_task_group(tg => {
    let server = omcp_make_server()
    let client = server
      .http_router(
        tg,
        allowed_origins=["http://allowed.test"],
        allow_session_termination=allow_term,
        session_id_generator=() => "session-1",
      )
      .to_client()
    let init_res = omcp_send(
      client,
      "POST",
      [
        ("content-type", "application/json"),
        ("accept", "application/json, text/event-stream"),
        ("origin", "http://allowed.test"),
      ],
      Some(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"oracle-client\",\"version\":\"1.0.0\"}}}",
      ),
    )
    let sid = init_res.headers.get("mcp-session-id").unwrap_or("")
    let del_res = omcp_send(
      client,
      "DELETE",
      [
        ("origin", "http://allowed.test"),
        ("mcp-session-id", sid),
        ("mcp-protocol-version", "2025-11-25"),
      ],
      None,
    )
    let m : Map[String, Json] = Map([])
    m["deleteStatus"] = Json::number(del_res.status.to_double())
    if allow_term {
      let after_res = omcp_send(
        client,
        "POST",
        [
          ("content-type", "application/json"),
          ("accept", "application/json, text/event-stream"),
          ("origin", "http://allowed.test"),
          ("mcp-session-id", sid),
          ("mcp-protocol-version", "2025-11-25"),
        ],
        Some(
          "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"ping\",\"params\":{}}",
        ),
      )
      m["afterStatus"] = Json::number(after_res.status.to_double())
    } else {
      m["allow"] = match del_res.headers.get("allow") {
        Some(a) => Json::string(a)
        None => Json::null()
      }
    }
    out = Json::object(m)
  })
  out
}

///|
async fn omcp_run_http_rpc(input : Json) -> Json {
  guard input is Object(o) else { fail("mcp oracle: http_rpc expects object") }
  let method_name = omcp_str(o, "method")
  let is_notif = omcp_bool(o, "notification", false)
  let params = o.get("params")
  let summarize = omcp_opt_str(o, "summarize")
  let mut out = Json::null()
  @async.with_task_group(tg => {
    let server = omcp_make_server()
    let client = server
      .http_router(
        tg,
        allowed_origins=["http://allowed.test"],
        allow_session_termination=true,
        session_id_generator=() => "session-1",
      )
      .to_client()
    let init_res = omcp_send(
      client,
      "POST",
      [
        ("content-type", "application/json"),
        ("accept", "application/json, text/event-stream"),
        ("origin", "http://allowed.test"),
      ],
      Some(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"oracle-client\",\"version\":\"1.0.0\"}}}",
      ),
    )
    let sid = init_res.headers.get("mcp-session-id").unwrap_or("")
    let sess_headers : Array[(String, String)] = [
      ("content-type", "application/json"),
      ("accept", "application/json, text/event-stream"),
      ("origin", "http://allowed.test"),
      ("mcp-session-id", sid),
      ("mcp-protocol-version", "2025-11-25"),
    ]
    if !is_notif {
      let _ = omcp_send(
        client,
        "POST",
        sess_headers,
        Some("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"),
      )
    }
    let req_obj : Map[String, Json] = Map([])
    req_obj["jsonrpc"] = Json::string("2.0")
    if !is_notif {
      req_obj["id"] = Json::number(100.0)
    }
    req_obj["method"] = Json::string(method_name)
    if params is Some(p) {
      req_obj["params"] = p
    }
    let res = omcp_send(
      client,
      "POST",
      sess_headers,
      Some(Json::object(req_obj).stringify()),
    )
    let text = omcp_resp_text(res)
    let m : Map[String, Json] = Map([])
    m["status"] = Json::number(res.status.to_double())
    if is_notif {
      m["body"] = if text.length() == 0 {
        Json::null()
      } else {
        @json.parse(text) catch {
          _ => Json::string(text)
        }
      }
      out = Json::object(m)
      return
    }
    let parsed = @json.parse(text) catch { _ => Json::null() }
    guard parsed is Object(pm) else {
      m["result"] = Json::null()
      out = Json::object(m)
      return
    }
    match summarize {
      Some("tools_list") => {
        let arr : Array[Json] = []
        if pm.get("result") is Some(Object(rm)) &&
          rm.get("tools") is Some(Array(ts)) {
          for t in ts {
            if t is Object(tm) {
              let item : Map[String, Json] = Map([])
              item["name"] = tm.get("name").unwrap_or(Json::null())
              item["description"] = tm
                .get("description")
                .unwrap_or(Json::null())
              arr.push(Json::object(item))
            }
          }
        }
        m["tools"] = Json::array(arr)
      }
      Some("resources_list") => {
        let arr : Array[Json] = []
        if pm.get("result") is Some(Object(rm)) &&
          rm.get("resources") is Some(Array(rs)) {
          for r in rs {
            if r is Object(rm2) {
              let item : Map[String, Json] = Map([])
              item["uri"] = rm2.get("uri").unwrap_or(Json::null())
              item["name"] = rm2.get("name").unwrap_or(Json::null())
              item["mimeType"] = rm2.get("mimeType").unwrap_or(Json::null())
              arr.push(Json::object(item))
            }
          }
        }
        m["resources"] = Json::array(arr)
      }
      Some("templates_list") => {
        let arr : Array[Json] = []
        if pm.get("result") is Some(Object(rm)) &&
          rm.get("resourceTemplates") is Some(Array(rs)) {
          for r in rs {
            if r is Object(rm2) {
              let item : Map[String, Json] = Map([])
              item["uriTemplate"] = rm2
                .get("uriTemplate")
                .unwrap_or(Json::null())
              item["name"] = rm2.get("name").unwrap_or(Json::null())
              item["mimeType"] = rm2.get("mimeType").unwrap_or(Json::null())
              arr.push(Json::object(item))
            }
          }
        }
        m["templates"] = Json::array(arr)
      }
      Some("prompts_list") => {
        let arr : Array[Json] = []
        if pm.get("result") is Some(Object(rm)) &&
          rm.get("prompts") is Some(Array(ps)) {
          for p in ps {
            if p is Object(pm2) {
              let item : Map[String, Json] = Map([])
              item["name"] = pm2.get("name").unwrap_or(Json::null())
              item["description"] = pm2
                .get("description")
                .unwrap_or(Json::null())
              let args_arr : Array[Json] = []
              if pm2.get("arguments") is Some(Array(as_)) {
                for a in as_ {
                  if a is Object(am) {
                    let ai : Map[String, Json] = Map([])
                    ai["name"] = am.get("name").unwrap_or(Json::null())
                    ai["required"] = am
                      .get("required")
                      .unwrap_or(Json::boolean(false))
                    args_arr.push(Json::object(ai))
                  }
                }
              }
              item["arguments"] = Json::array(args_arr)
              arr.push(Json::object(item))
            }
          }
        }
        m["prompts"] = Json::array(arr)
      }
      Some("tool_error") =>
        if pm.get("result") is Some(Object(rm)) {
          m["isError"] = rm.get("isError").unwrap_or(Json::boolean(false))
          let kind = if rm.get("_meta") is Some(Object(meta)) &&
            meta.get("website.effect/toolError") is Some(Object(te)) {
            te.get("kind").unwrap_or(Json::null())
          } else {
            Json::null()
          }
          m["toolErrorKind"] = kind
          let has_text = if rm.get("content") is Some(Array(cs)) &&
            cs.length() > 0 &&
            cs[0] is Object(c0) &&
            c0.get("text") is Some(String(s)) {
            s.length() > 0
          } else {
            false
          }
          m["hasText"] = Json::boolean(has_text)
        } else {
          m["isError"] = Json::boolean(false)
          m["toolErrorKind"] = Json::null()
          m["hasText"] = Json::boolean(false)
        }
      _ =>
        if pm.get("error") is Some(Object(em)) {
          m["errorCode"] = em.get("code").unwrap_or(Json::null())
        } else {
          m["result"] = pm.get("result").unwrap_or(Json::null())
        }
    }
    out = Json::object(m)
  })
  out
}

///|
fn omcp_client_error_json(err : @Mcp.McpClientError) -> Json {
  let m : Map[String, Json] = Map([])
  m["ok"] = Json::boolean(false)
  match err.reason() {
    ProtocolError(code~, ..) => {
      m["reasonTag"] = Json::string("ProtocolError")
      m["code"] = match code {
        Some(c) => Json::number(c.to_double())
        None => Json::null()
      }
    }
    TransportError(..) => {
      m["reasonTag"] = Json::string("TransportError")
      m["code"] = Json::null()
    }
    TimeoutError(..) => {
      m["reasonTag"] = Json::string("TimeoutError")
      m["code"] = Json::null()
    }
    _ => {
      m["reasonTag"] = Json::string("Other")
      m["code"] = Json::null()
    }
  }
  Json::object(m)
}

///|
async fn omcp_run_client_op(input : Json) -> Json {
  guard input is Object(o) else { fail("mcp oracle: client_op expects object") }
  let op = omcp_str(o, "op")
  let mut out = Json::null()
  @async.with_task_group(tg => {
    let server = omcp_make_server()
    let http_client = server
      .http_router(
        tg,
        allowed_origins=["http://allowed.test"],
        allow_session_termination=true,
        session_id_generator=() => "session-1",
      )
      .to_client()
    let client = @Mcp.McpClient::http(
      tg,
      "http://mcp.test/mcp",
      http_client~,
      headers=[("origin", "http://allowed.test")],
      protocol_version=@Mcp.ProtocolVersion::v2025_11_25(),
      client_info=@Mcp.Implementation::make("oracle-client", "1.0.0"),
    )
    match op {
      "handshake" => {
        let m : Map[String, Json] = Map([])
        m["protocolVersion"] = Json::string(
          client.protocol_version().to_string(),
        )
        m["serverInfo"] = match client.server_info() {
          Some(info) => info.to_json()
          None => Json::null()
        }
        let caps = client.capabilities()
        m["hasTools"] = Json::boolean(caps.tools)
        m["hasResources"] = Json::boolean(caps.resources)
        m["hasPrompts"] = Json::boolean(caps.prompts)
        out = Json::object(m)
      }
      "tools" => {
        let tools = client.list_tools()
        let ok_res = client.call_tool(
          "add",
          arguments=Json::object({
            "a": Json::number(10.0),
            "b": Json::number(25.0),
          }),
        )
        let err_res = client.call_tool(
          "fail_tool",
          arguments=Json::object({ "msg": Json::string("bad") }),
        )
        let m : Map[String, Json] = Map([])
        m["toolNames"] = Json::array(tools.map(t => Json::string(t.name)))
        m["okContent"] = Json::array(ok_res.content.map(c => c.to_json()))
        m["okIsError"] = Json::boolean(ok_res.is_error.unwrap_or(false))
        m["errContent"] = Json::array(err_res.content.map(c => c.to_json()))
        m["errIsError"] = Json::boolean(err_res.is_error.unwrap_or(false))
        out = Json::object(m)
      }
      "resources" => {
        let resources = client.list_resources()
        let text_res = client.read_resource("memo://greeting")
        let blob_res = client.read_resource("memo://blob")
        let tmpl_res = client.read_resource("memo://items/99")
        let m : Map[String, Json] = Map([])
        m["uris"] = Json::array(resources.map(r => Json::string(r.uri)))
        m["text"] = Json::array(text_res.contents.map(c => c.to_json()))
        let blob_arr : Array[Json] = []
        for c in blob_res.contents {
          match c {
            BlobResourceContents(uri~, mime_type~, blob~, ..) => {
              let bm : Map[String, Json] = Map([])
              bm["uri"] = Json::string(uri)
              bm["mimeType"] = match mime_type {
                Some(mt) => Json::string(mt)
                None => Json::null()
              }
              bm["blob"] = Json::string(blob)
              blob_arr.push(Json::object(bm))
            }
            _ => blob_arr.push(c.to_json())
          }
        }
        m["blob"] = Json::array(blob_arr)
        m["tmpl"] = Json::array(tmpl_res.contents.map(c => c.to_json()))
        out = Json::object(m)
      }
      "prompts_and_complete" => {
        let prompts = client.list_prompts()
        let got = client.get_prompt("greet", arguments=[("name", "Effect")])
        let m : Map[String, Json] = Map([])
        m["promptNames"] = Json::array(prompts.map(p => Json::string(p.name)))
        m["messages"] = Json::array(got.messages.map(msg => msg.to_json()))
        out = Json::object(m)
      }
      "error_missing_prompt" =>
        out = try {
          let _ = client.get_prompt("no_such_prompt")
          Json::object({ "ok": Json::boolean(true) })
        } catch {
          err => omcp_client_error_json(err)
        }
      "error_missing_resource" =>
        out = try {
          let _ = client.read_resource("memo://missing")
          Json::object({ "ok": Json::boolean(true) })
        } catch {
          err => omcp_client_error_json(err)
        }
      _ => fail("mcp oracle: unknown client op \{op}")
    }
    client.close()
  })
  out
}

///|
async fn omcp_run_client_sse(input : Json) -> Json {
  guard input is Object(o) else {
    fail("mcp oracle: client_sse expects object")
  }
  let mode = omcp_str(o, "mode")
  let make_sse : (Json, Json) -> String = (id, result) => {
    let msg : Map[String, Json] = Map([])
    msg["jsonrpc"] = Json::string("2.0")
    msg["id"] = id
    msg["result"] = result
    let line = "event: message\ndata: " + Json::object(msg).stringify() + "\n\n"
    if mode == "comment_and_notification" {
      ": keepalive\nretry: 1000\nevent: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\",\"params\":{\"level\":\"info\",\"data\":\"hi\"}}\n\n" +
      line
    } else {
      line
    }
  }
  let fake_http = @Http.HttpClient::make((req, _scope) => {
    if req.http_method is Delete {
      return Success(@Http.HttpClientResponse::make(req, 204))
    }
    let body_text = match req.body {
      BytesBody(b, ..) => @utf8.decode_lossy(b[:])
      _ => ""
    }
    let parsed = @json.parse(body_text) catch { _ => Json::null() }
    guard parsed is Object(m) else {
      return Success(@Http.HttpClientResponse::make(req, 200))
    }
    let meth = match m.get("method") {
      Some(String(s)) => s
      _ => ""
    }
    let id = m.get("id").unwrap_or(Json::null())
    if meth == "notifications/initialized" {
      return Success(@Http.HttpClientResponse::make(req, 202))
    }
    if meth == "initialize" {
      let sse = make_sse(
        id,
        Json::object({
          "protocolVersion": Json::string("2025-11-25"),
          "capabilities": Json::object({ "tools": Json::object({}) }),
          "serverInfo": Json::object({
            "name": Json::string("sse-server"),
            "version": Json::string("1.0.0"),
          }),
        }),
      )
      return Success(
        @Http.HttpClientResponse::make(
          req,
          200,
          headers=@Http.Headers::from_input([
            ("content-type", "text/event-stream"),
            ("mcp-session-id", "sse-sess-1"),
          ]),
          body=@Http.HttpBody::text(sse, content_type="text/event-stream"),
        ),
      )
    }
    if meth == "tools/list" {
      let sse = make_sse(
        id,
        Json::object({
          "tools": Json::array([
            Json::object({
              "name": Json::string("ping_tool"),
              "inputSchema": Json::object({
                "type": Json::string("object"),
                "properties": Json::object({}),
              }),
            }),
          ]),
        }),
      )
      return Success(
        @Http.HttpClientResponse::make(
          req,
          200,
          headers=@Http.Headers::from_input([
            ("content-type", "text/event-stream"),
          ]),
          body=@Http.HttpBody::text(sse, content_type="text/event-stream"),
        ),
      )
    }
    if meth == "tools/call" {
      let sse = make_sse(
        id,
        Json::object({
          "content": Json::array([
            Json::object({
              "type": Json::string("text"),
              "text": Json::string("sse-pong"),
            }),
          ]),
          "isError": Json::boolean(false),
        }),
      )
      return Success(
        @Http.HttpClientResponse::make(
          req,
          200,
          headers=@Http.Headers::from_input([
            ("content-type", "text/event-stream"),
          ]),
          body=@Http.HttpBody::text(sse, content_type="text/event-stream"),
        ),
      )
    }
    Success(@Http.HttpClientResponse::make(req, 200))
  })
  let mut out = Json::null()
  @async.with_task_group(tg => {
    let client = @Mcp.McpClient::http(
      tg,
      "http://sse.test/mcp",
      http_client=fake_http,
      protocol_version=@Mcp.ProtocolVersion::v2025_11_25(),
      client_info=@Mcp.Implementation::make("sse-client", "1.0.0"),
    )
    let tools = client.list_tools()
    let res = client.call_tool("ping_tool", arguments=Json::object({}))
    let m : Map[String, Json] = Map([])
    m["serverName"] = match client.server_info() {
      Some(info) => Json::string(info.name)
      None => Json::null()
    }
    m["toolNames"] = Json::array(tools.map(t => Json::string(t.name)))
    m["content"] = Json::array(res.content.map(c => c.to_json()))
    out = Json::object(m)
    client.close()
  })
  out
}

///|
/// The stdio oracle server: the HTTP oracle server plus the registration and
/// logging tools used by the stdio dynamic-registration cases.
fn omcp_make_stdio_server() -> @Mcp.McpServer raise {
  let server = omcp_make_server()
  let no_params = @Schema.Schema::struct1(
    @Schema.Field::optional("unused", @Schema.Schema::string()),
    build=x => x,
    deconstruct=x => x,
  )
  let dyn_toolkit = @Mcp.McpToolkit::make([
    @Mcp.McpTool::make(
      "dyn",
      description="dyn tool",
      parameters=no_params,
      success=@Schema.Schema::string(),
      handler=(_, _) => "d",
    ),
  ])
  server.register_tool(
    @Mcp.McpTool::make(
      "reg_tool",
      parameters=no_params,
      success=@Schema.Schema::string(),
      handler=(_, _) => {
        server.register_toolkit(dyn_toolkit)
        @async.sleep(20)
        "registered"
      },
    ),
  )
  server.register_tool(
    @Mcp.McpTool::make(
      "reg_resource",
      parameters=no_params,
      success=@Schema.Schema::string(),
      handler=(_, _) => {
        server.register_resource(
          @Mcp.Resource::make("memo://fromtool", "fromtool"),
          content=_ => ResourceText("from tool"),
        )
        @async.sleep(20)
        "registered"
      },
    ),
  )
  server.register_tool(
    @Mcp.McpTool::make(
      "reg_prompt",
      parameters=no_params,
      success=@Schema.Schema::string(),
      handler=(_, _) => {
        server.register_prompt(
          {
            name: "fromtool",
            title: None,
            description: None,
            arguments: None,
            icons: None,
            meta: None,
          },
          content=(_, _) => PromptText("from tool prompt"),
        )
        @async.sleep(20)
        "registered"
      },
    ),
  )
  server
}

///|
fn omcp_dyn_toolkit() -> @Mcp.McpToolkit raise {
  let no_params = @Schema.Schema::struct1(
    @Schema.Field::optional("unused", @Schema.Schema::string()),
    build=x => x,
    deconstruct=x => x,
  )
  @Mcp.McpToolkit::make([
    @Mcp.McpTool::make(
      "dyn",
      description="dyn tool",
      parameters=no_params,
      success=@Schema.Schema::string(),
      handler=(_, _) => "d",
    ),
  ])
}

///|
fn omcp_stdio_action(server : @Mcp.McpServer, action : String) -> Unit raise {
  match action {
    "register_tool" => server.register_toolkit(omcp_dyn_toolkit())
    "register_resource" =>
      server.register_resource(@Mcp.Resource::make("memo://dyn", "dynres"), content=_ => {
        ResourceText("dyn content")
      })
    "register_prompt" =>
      server.register_prompt(
        {
          name: "dynprompt",
          title: None,
          description: None,
          arguments: None,
          icons: None,
          meta: None,
        },
        content=(_, _) => PromptText("dyn prompt"),
      )
    _ => {
      guard action.has_prefix("log_") else {
        fail("mcp oracle: unknown stdio action \{action}")
      }
      let level = action[4:].to_owned()
      guard @Mcp.LoggingLevel::parse(level) is Some(l) else {
        fail("mcp oracle: unknown log level \{level}")
      }
      server.log(l, Json::string("\{level} msg"))
    }
  }
}

///|
/// Summarize stdio output lines like the fixture generator: list results keep
/// only item names.
fn omcp_stdio_message(line : String) -> Json {
  let parsed = @json.parse(line) catch { _ => return Json::string(line) }
  guard parsed is Object(m) else { return parsed }
  guard m.get("result") is Some(Object(r)) else { return parsed }
  let result : Map[String, Json] = Map([])
  for k, v in r {
    result[k] = v
  }
  let summaries : Array[(String, String)] = [
    ("tools", "name"),
    ("resources", "uri"),
    ("prompts", "name"),
    ("resourceTemplates", "uriTemplate"),
  ]
  for s in summaries {
    if r.get(s.0) is Some(Array(items)) {
      result[s.0] = Json::array(
        items.map(i => {
          if i is Object(im) {
            im.get(s.1).unwrap_or(Json::null())
          } else {
            i
          }
        }),
      )
    }
  }
  let out : Map[String, Json] = Map([])
  for k, v in m {
    out[k] = v
  }
  out["result"] = Json::object(result)
  Json::object(out)
}

///|

///|
/// Summarize a tool error result like the `tool_error` summarizer of
/// `http_rpc`: `isError`, the Effect tool error kind and whether text exists.
fn omcp_stdio_tool_error(msg : Json) -> Json {
  guard msg is Object(m) && m.get("result") is Some(Object(r)) else {
    return msg
  }
  guard r.get("isError") is Some(True) else { return msg }
  let kind = if r.get("_meta") is Some(Object(meta)) &&
    meta.get("website.effect/toolError") is Some(Object(te)) {
    te.get("kind").unwrap_or(Json::null())
  } else {
    Json::null()
  }
  let has_text = if r.get("content") is Some(Array(cs)) &&
    cs.length() > 0 &&
    cs[0] is Object(c0) &&
    c0.get("text") is Some(String(s)) {
    s.length() > 0
  } else {
    false
  }
  Json::object({
    "jsonrpc": m.get("jsonrpc").unwrap_or(Json::null()),
    "id": m.get("id").unwrap_or(Json::null()),
    "result": Json::object({
      "isError": Json::boolean(true),
      "toolErrorKind": kind,
      "hasText": Json::boolean(has_text),
    }),
  })
}

///|
async fn omcp_run_stdio(input : Json) -> Json {
  guard input is Object(o) && o.get("steps") is Some(Array(steps)) else {
    fail("mcp oracle: stdio expects steps")
  }
  let tool_error = o.get("summarize") is Some(String("tool_error"))
  let messages : Array[Json] = []
  @async.with_task_group(tg => {
    let server = omcp_make_stdio_server()
    let inq : @async.Queue[Bytes?] = @async.Queue(kind=Unbounded)
    let outq : @async.Queue[String] = @async.Queue(kind=Unbounded)
    let task = tg.spawn(allow_failure=true, async fn() {
      server.serve_ndjson(queue_stream(inq), line_sink(outq))
    })
    @async.sleep(50)
    for s in steps {
      if s is Object(sm) {
        if sm.get("line") is Some(String(line)) {
          ignore(inq.try_put(Some(@utf8.encode(line + "\n"))))
        } else if sm.get("action") is Some(String(action)) {
          omcp_stdio_action(server, action)
        }
      }
      @async.sleep(200)
    }
    ignore(inq.try_put(None))
    task.wait() catch {
      _ => ()
    }
    while outq.try_get() is Some(line) {
      let msg = omcp_stdio_message(line)
      messages.push(if tool_error { omcp_stdio_tool_error(msg) } else { msg })
    }
  })
  Json::object({ "messages": Json::array(messages) })
}

///|
/// The `features` profile of the `http_raw` oracle: empty-parameter tools,
/// a global visibility gate hiding `hidden`, a resource, a skill and a tool source.
fn omcp_feature_tool(name : String, text : String) -> @Mcp.McpTool raise {
  @Mcp.McpTool::make(
    name,
    parameters=@Schema.Schema::record(
      (@Schema.Schema::never() : @Schema.Schema[Unit]),
    ),
    success=@Schema.Schema::string(),
    handler=(_, _) => text,
  )
}

///|
fn omcp_make_features_server() -> @Mcp.McpServer raise {
  let server = @Mcp.McpServer::make(name="oracle-mcp", version="1.0.0", protocols=[
    @Mcp.ProtocolVersion::v2025_11_25(),
    @Mcp.ProtocolVersion::v2025_06_18(),
    @Mcp.ProtocolVersion::v2025_03_26(),
    @Mcp.ProtocolVersion::v2024_11_05(),
  ])
  server.register_tool(omcp_feature_tool("plain", "p"))
  server.register_tool(omcp_feature_tool("ro", "r"))
  server.register_tool(omcp_feature_tool("hidden", "h"))
  server.register_tool(omcp_feature_tool("secret", "s"))
  server.register_middleware(
    @Mcp.McpServer::visibility(options => options.target != "hidden"),
  )
  server.register_resource(
    @Mcp.Resource::make("memo://a", "a", annotations=@Mcp.Annotations::make()),
    content=_ => ResourceText("A"),
  )
  server.register_skill("skill://billing/refunds/SKILL.md", [
    @Mcp.SkillFile::text(
      "SKILL.md", "---\nname: refunds\ndescription: Process refunds\n---\n\nBody\n",
    ),
    @Mcp.SkillFile::text("references/policy.md", "Policy\n"),
    @Mcp.SkillFile::bytes("img/logo.png", b"\x89PNG"),
  ])
  server.register_tool_source(
    @Mcp.McpToolSource::make(
      list=_ => {
        [
          @Mcp.Tool::from_json(
            Json::object({
              "name": Json::string("dyn_src"),
              "inputSchema": Json::object({
                "type": Json::string("object"),
                "properties": Json::object({}),
              }),
            }),
          ),
          @Mcp.Tool::from_json(
            Json::object({
              "name": Json::string("plain"),
              "inputSchema": Json::object({ "type": Json::string("object") }),
            }),
          ),
        ]
      },
      call=(name, payload, _) => {
        if name == "dyn_src" {
          {
            content: [@Mcp.ContentBlock::text("src:" + payload.stringify())],
            structured_content: None,
            is_error: None,
            meta: None,
          }
        } else {
          raise @Mcp.McpError::invalid_params("Tool '\{name}' not found")
        }
      },
      owns=n => n.has_prefix("dyn_"),
    ),
  )
  server
}

///|
/// Drop `_tag` keys like the fixture generator's `stripTags`.
fn omcp_strip_tags(v : Json) -> Json {
  match v {
    Array(xs) => Json::array(xs.map(omcp_strip_tags))
    Object(m) => {
      let out : Map[String, Json] = Map([])
      for k, x in m {
        if k != "_tag" {
          out[k] = omcp_strip_tags(x)
        }
      }
      Json::object(out)
    }
    _ => v
  }
}

///|
/// Raw HTTP POST bodies (single-request ids, batches, envelope edges) and the
/// skills / visibility / tool-source `features` profile.
async fn omcp_run_http_raw(input : Json) -> Json {
  guard input is Object(o) else { fail("mcp oracle: http_raw expects object") }
  let profile = omcp_str(o, "profile")
  let version = omcp_str(o, "version")
  let session = omcp_str(o, "session")
  let body = omcp_str(o, "body")
  let initialized = omcp_bool(o, "initialized", true)
  let mut out = Json::null()
  @async.with_task_group(tg => {
    let server = if profile == "features" {
      omcp_make_features_server()
    } else {
      omcp_make_server()
    }
    let client = server
      .http_router(
        tg,
        allowed_origins=["http://allowed.test"],
        allow_session_termination=true,
        session_id_generator=() => "session-1",
      )
      .to_client()
    let headers : Array[(String, String)] = [
      ("content-type", "application/json"),
      ("accept", "application/json, text/event-stream"),
      ("origin", "http://allowed.test"),
    ]
    if session == "active" {
      let init_res = omcp_send(
        client,
        "POST",
        headers,
        Some(
          "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"\{version}\",\"capabilities\":{},\"clientInfo\":{\"name\":\"oracle-client\",\"version\":\"1.0.0\"}}}",
        ),
      )
      let sid = init_res.headers.get("mcp-session-id").unwrap_or("")
      ignore(omcp_resp_text(init_res))
      headers.push(("mcp-session-id", sid))
      headers.push(("mcp-protocol-version", version))
      if initialized {
        let n = omcp_send(
          client,
          "POST",
          headers,
          Some("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"),
        )
        ignore(omcp_resp_text(n))
      }
    } else if session == "unknown" {
      headers.push(("mcp-session-id", "no-such-session"))
    }
    let res = omcp_send(client, "POST", headers, Some(body))
    let text = omcp_resp_text(res)
    let parsed = if text.trim().length() == 0 {
      Json::null()
    } else {
      omcp_strip_tags(@json.parse(text)) catch {
        _ => Json::string(text)
      }
    }
    out = Json::object({
      "status": Json::number(res.status.to_double()),
      "contentType": match res.headers.get("content-type") {
        Some(ct) => Json::string(ct)
        None => Json::null()
      },
      "body": parsed,
    })
  })
  out
}

///|
/// JavaScript `String(id)` for a JSON-RPC id.
fn omcp_js_string(id : Json) -> String {
  match id {
    String(s) => s
    Number(n, ..) =>
      if n == n.trunc() && n.abs() < 1000000000000000000000.0 {
        n.to_int64().to_string()
      } else {
        n.to_string()
      }
    Null => "null"
    True => "true"
    False => "false"
    other => other.stringify()
  }
}

///|
/// SSE body variants of the `client_sse` framing edge cases (Effect generator modes).
fn omcp_sse_mode_body(mode : String, id : Json, result : Json) -> String raise {
  let msg : Map[String, Json] = Map([])
  msg["jsonrpc"] = Json::string("2.0")
  msg["id"] = id
  msg["result"] = result
  let r = Json::object(msg).stringify()
  let resp = "data: " + r + "\n\n"
  match mode {
    "crlf" => "event: message\r\ndata: " + r + "\r\n\r\n"
    "cr_only" => "data: " + r + "\r\r"
    "multiline_data" => {
      let i = match r.find(",") {
        Some(i) => i + 1
        None => 1
      }
      "data: " +
      r.unsafe_substring(start=0, end=i) +
      "\ndata: " +
      r.unsafe_substring(start=i, end=r.length()) +
      "\n\n"
    }
    "no_space_after_colon" => "data:" + r + "\n\n"
    "no_trailing_blank_line" => "data: " + r
    "bom" => "\u{feff}data: " + r + "\n\n"
    "id_and_retry_fields" => "id: 42\nretry: 5\n" + resp
    "other_event_type" => "event: endpoint\n" + resp
    "empty_data_then_response" => "data:\n\n" + resp
    "comments_only_then_response" => ": a\n:\n\n" + resp
    "unknown_fields" => "foo: bar\n" + resp
    "notification_before" =>
      "data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\",\"params\":{\"progressToken\":1,\"progress\":1}}\n\n" +
      resp
    "request_before" =>
      "data: {\"jsonrpc\":\"2.0\",\"id\":\"srv-1\",\"method\":\"ping\"}\n\n" +
      resp
    "other_id_before" => {
      let other = match id {
        Number(n, ..) => Json::number(n + 1000.0)
        String(s) => Json::string(s + "x")
        _ => id
      }
      let om : Map[String, Json] = Map([])
      om["jsonrpc"] = Json::string("2.0")
      om["id"] = other
      om["result"] = Json::object({})
      "data: " + Json::object(om).stringify() + "\n\n" + resp
    }
    "error_response" => {
      let em : Map[String, Json] = Map([])
      em["jsonrpc"] = Json::string("2.0")
      em["id"] = id
      em["error"] = Json::object({
        "code": Json::number(-32603.0),
        "message": Json::string("Internal error"),
      })
      "data: " + Json::object(em).stringify() + "\n\n"
    }
    "null_id_error_before" =>
      "data: {\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}\n\n" +
      resp
    "ends_without_response" => ": keepalive\n\n"
    "empty_body" => ""
    "malformed_json" => "data: {not json\n\n"
    "malformed_then_response" => "data: {not json\n\n" + resp
    "invalid_message" => "data: {\"jsonrpc\":\"2.0\",\"foo\":1}\n\n"
    "data_after_response" =>
      resp +
      "data: " +
      Json::object({
        "jsonrpc": Json::string("2.0"),
        "id": id,
        "result": Json::object({ "tools": Json::array([]) }),
      }).stringify() +
      "\n\n"
    "multiple_leading_spaces" => "data:  " + r + "\n\n"
    "colon_in_comment" => ":comment:with:colons\n\n" + resp
    "multiple_blank_lines" => "\n\n\n" + resp + "\n"
    "field_without_colon" => "event\n" + resp
    "utf8_comment_and_data" => ": 你好 🚀\n\n" + resp
    "two_notifications_before" =>
      "data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}\n\n" +
      "data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/resources/list_changed\"}\n\n" +
      resp
    "retry_non_numeric" => "retry: abc\n" + resp
    "event_message_explicit" => "event: message\n" + resp
    "mixed_crlf_lf" => "event: message\r\ndata: " + r + "\n\n"
    "tab_after_colon" => "data:\t" + r + "\n\n"
    "uppercase_data_field" => "Data: " + r + "\n\n"
    "empty_event_field" => "event:\ndata: " + r + "\n\n"
    "id_field_only" => "id: abc\n" + resp
    "retry_field_only" => "retry: 2500\n" + resp
    "leading_space_before_field" => " data: " + r + "\n\n"
    "trailing_spaces_after_data" => "data: " + r + "   \n\n"
    "three_data_lines" => {
      let a = r.length() / 3
      let b = 2 * r.length() / 3
      "data: " +
      r[0:a].to_owned() +
      "\ndata: " +
      r[a:b].to_owned() +
      "\ndata: " +
      r[b:].to_owned() +
      "\n\n"
    }
    "crlf_multiline_data" => {
      let i = match r.find(",") {
        Some(i) => i + 1
        None => 1
      }
      "data: " +
      r[0:i].to_owned() +
      "\r\ndata: " +
      r[i:].to_owned() +
      "\r\n\r\n"
    }
    "lf_then_cr_blank" => "data: " + r + "\n\r\n"
    "json_array_data" => "data: [1,2]\n\n"
    "jsonrpc_1_0_response" => {
      let jm : Map[String, Json] = Map([])
      jm["jsonrpc"] = Json::string("1.0")
      jm["id"] = id
      jm["result"] = result
      "data: " + Json::object(jm).stringify() + "\n\n"
    }
    "result_and_error" => {
      let jm : Map[String, Json] = Map([])
      jm["jsonrpc"] = Json::string("2.0")
      jm["id"] = id
      jm["result"] = result
      jm["error"] = Json::object({
        "code": Json::number(-32603.0),
        "message": Json::string("both"),
      })
      "data: " + Json::object(jm).stringify() + "\n\n"
    }
    "comment_without_space" => ":keepalive\n" + resp
    "whitespace_only_body" => "\n\n  \n"
    "comment_only_body" => ": keepalive\n\n"
    "data_null" => "data: null\n\n"
    "data_scalar_string" => "data: \"hello\"\n\n"
    "batch_array_response" =>
      "data: " + Json::array([Json::object(msg)]).stringify() + "\n\n"
    "crlf_no_trailing_blank" => "data: " + r + "\r\n"
    "logging_notification_before" =>
      "data: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\",\"params\":{\"level\":\"info\",\"data\":\"log\"}}\n\n" +
      resp
    "string_id_mismatch_before" => {
      let om : Map[String, Json] = Map([])
      om["jsonrpc"] = Json::string("2.0")
      om["id"] = Json::string(omcp_js_string(id) + "-other")
      om["result"] = Json::object({})
      "data: " + Json::object(om).stringify() + "\n\n" + resp
    }
    "error_after_response" =>
      resp +
      "data: {\"jsonrpc\":\"2.0\",\"id\":" +
      id.stringify() +
      ",\"error\":{\"code\":-1,\"message\":\"late\"}}\n\n"
    "data_with_json_whitespace" =>
      "data:   " + r.replace_all(old=",", new=", ") + "\n\n"
    "event_message_crlf" => "event: message\r\nid: 1\r\ndata: " + r + "\r\n\r\n"
    "bom_then_comment" => "\u{feff}: bom comment\n\n" + resp
    "empty_data_lines_between" => {
      let i = match r.find(",") {
        Some(i) => i + 1
        None => 1
      }
      "data: " +
      r[0:i].to_owned() +
      "\ndata:\ndata: " +
      r[i:].to_owned() +
      "\n\n"
    }
    _ => fail("mcp oracle: unknown client_sse mode \{mode}")
  }
}

///|
fn omcp_sse_reason_tag(err : Error) -> String {
  if err is @Mcp.McpClientError(reason~) {
    match reason {
      ProtocolError(..) => "ProtocolError"
      TransportError(..) => "TransportError"
      TimeoutError(..) => "TimeoutError"
      _ => "Other"
    }
  } else {
    "defect"
  }
}

///|
/// The new `client_sse` modes: construct the client (initialize over SSE), list tools,
/// and report `ok` plus the failure reason tag like the Effect generator.
async fn omcp_run_client_sse_mode(mode : String) -> Json {
  let fake_http = @Http.HttpClient::make((req, _scope) => {
    if req.http_method is Delete {
      return Success(@Http.HttpClientResponse::make(req, 204))
    }
    let body_text = match req.body {
      BytesBody(b, ..) => @utf8.decode_lossy(b[:])
      _ => ""
    }
    let parsed = @json.parse(body_text) catch { _ => Json::null() }
    let meth = if parsed is Object(m) {
      match m.get("method") {
        Some(String(s)) => s
        _ => ""
      }
    } else {
      ""
    }
    let id = if parsed is Object(m) {
      m.get("id").unwrap_or(Json::null())
    } else {
      Json::null()
    }
    if meth == "notifications/initialized" {
      return Success(@Http.HttpClientResponse::make(req, 202))
    }
    if meth == "initialize" {
      let sse = omcp_sse_mode_body(
        mode,
        id,
        Json::object({
          "protocolVersion": Json::string("2025-11-25"),
          "capabilities": Json::object({ "tools": Json::object({}) }),
          "serverInfo": Json::object({
            "name": Json::string("sse-server"),
            "version": Json::string("1.0.0"),
          }),
        }),
      )
      return Success(
        @Http.HttpClientResponse::make(
          req,
          200,
          headers=@Http.Headers::from_input([
            ("content-type", "text/event-stream"),
            ("mcp-session-id", "sse-sess-1"),
          ]),
          body=@Http.HttpBody::text(sse, content_type="text/event-stream"),
        ),
      )
    }
    if meth == "tools/list" {
      let sse = omcp_sse_mode_body(
        mode,
        id,
        Json::object({
          "tools": Json::array([
            Json::object({
              "name": Json::string("ping_tool"),
              "inputSchema": Json::object({
                "type": Json::string("object"),
                "properties": Json::object({}),
              }),
            }),
          ]),
        }),
      )
      return Success(
        @Http.HttpClientResponse::make(
          req,
          200,
          headers=@Http.Headers::from_input([
            ("content-type", "text/event-stream"),
          ]),
          body=@Http.HttpBody::text(sse, content_type="text/event-stream"),
        ),
      )
    }
    Success(
      @Http.HttpClientResponse::make(
        req,
        200,
        headers=@Http.Headers::from_input([("content-type", "application/json")]),
        body=@Http.HttpBody::text("{}", content_type="application/json"),
      ),
    )
  })
  let mut out = Json::null()
  @async.with_task_group(tg => {
    out = try {
      let client = @Mcp.McpClient::http(
        tg,
        "http://sse.test/mcp",
        http_client=fake_http,
        protocol_version=@Mcp.ProtocolVersion::v2025_11_25(),
        client_info=@Mcp.Implementation::make("sse-client", "1.0.0"),
      )
      let tools = client.list_tools()
      let m : Map[String, Json] = Map([])
      m["ok"] = Json::boolean(true)
      m["serverName"] = match client.server_info() {
        Some(info) => Json::string(info.name)
        None => Json::null()
      }
      m["toolNames"] = Json::array(tools.map(t => Json::string(t.name)))
      client.close()
      Json::object(m)
    } catch {
      err =>
        Json::object({
          "ok": Json::boolean(false),
          "reasonTag": Json::string(omcp_sse_reason_tag(err)),
        })
    }
  })
  out
}

///|
async test "oracle mcp: live Effect 4.2.0 McpServer and McpClient match Effect" {
  let doc = @json.parse(oracle_mcp_fixture)
  guard doc is Object(top) && top.get("cases") is Some(Array(cases)) else {
    fail("mcp oracle: malformed fixture")
  }
  let async_by_key : Map[String, Json] = Map([])
  for c in cases {
    guard c is Object(obj) && obj.get("op") is Some(String(op)) else {
      continue
    }
    let input = obj.get("in").unwrap_or(Json::null())
    let res = match op {
      "http_step" =>
        omcp_run_http_step(input) catch {
          _ => Json::object({ "raised": Json::boolean(true) })
        }
      "http_init" =>
        omcp_run_http_init(input) catch {
          _ => Json::object({ "raised": Json::boolean(true) })
        }
      "http_session_delete" =>
        omcp_run_http_session_delete(input) catch {
          _ => Json::object({ "raised": Json::boolean(true) })
        }
      "http_rpc" =>
        omcp_run_http_rpc(input) catch {
          _ => Json::object({ "raised": Json::boolean(true) })
        }
      "client_op" =>
        omcp_run_client_op(input) catch {
          _ => Json::object({ "raised": Json::boolean(true) })
        }
      "client_sse" =>
        if input is Object(cm) &&
          cm.get("mode") is Some(String(mode)) &&
          mode != "basic" &&
          mode != "comment_and_notification" {
          omcp_run_client_sse_mode(mode) catch {
            _ => Json::object({ "raised": Json::boolean(true) })
          }
        } else {
          omcp_run_client_sse(input) catch {
            _ => Json::object({ "raised": Json::boolean(true) })
          }
        }
      "http_raw" =>
        omcp_run_http_raw(input) catch {
          _ => Json::object({ "raised": Json::boolean(true) })
        }
      "stdio" =>
        omcp_run_stdio(input) catch {
          _ => Json::object({ "raised": Json::boolean(true) })
        }
      _ => Json::string("unknown op")
    }
    async_by_key["\{op}:\{input.stringify()}"] = res
  }
  oracle_check("mcp", oracle_mcp_fixture, oracle_mcp_allowlist, (op, input) => {
    async_by_key
    .get("\{op}:\{input.stringify()}")
    .unwrap_or(Json::string("missing async result"))
  })
}
