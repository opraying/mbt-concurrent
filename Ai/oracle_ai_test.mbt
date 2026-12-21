///|
// Differential oracle test for Ai against live Effect 4.2.0:
//   - @effect/ai-openai-compat (Chat Completions)
//   - @effect/ai-openai (Responses API)
//   - @effect/ai-anthropic (Messages API)
//   - LanguageModel.defaultCodecTransformer, toCodecOpenAI, toCodecAnthropic
//   - Prompt operations & Chat JSON round-trip
//   - AiError helpers
// Fixture: scripts/oracle/suites/ai.mjs (98 cases).

///|
fn oai_str(o : Map[String, Json], key : String) -> String raise {
  guard o.get(key) is Some(String(s)) else {
    fail("ai oracle: missing string \{key}")
  }
  s
}

///|
fn oai_opt_str(o : Map[String, Json], key : String) -> String? {
  match o.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn oai_opt_double(o : Map[String, Json], key : String) -> Double? {
  match o.get(key) {
    Some(Number(n, ..)) => Some(n)
    _ => None
  }
}

///|
fn oai_opt_int32(o : Map[String, Json], key : String) -> Int32? {
  match o.get(key) {
    Some(Number(n, ..)) => Some(n.to_int())
    _ => None
  }
}

///|
fn oai_url_path(url : String) -> String {
  let no_query = match url.find("?") {
    Some(q) => url[:q].to_owned()
    None => url
  }
  match no_query.find("://") {
    Some(scheme_end) => {
      let rest = no_query[scheme_end + 3:].to_owned()
      match rest.find("/") {
        Some(slash) => rest[slash:].to_owned()
        None => "/"
      }
    }
    None => no_query
  }
}

///|
fn oai_finish_reason_str(r : @Ai.FinishReason) -> String {
  match r {
    Stop => "stop"
    Length => "length"
    ContentFilter => "content-filter"
    ToolCalls => "tool-calls"
    Error => "error"
    Pause => "pause"
    Other => "other"
    Unknown => "unknown"
  }
}

///|
fn oai_usage_json(u : @Ai.Usage) -> Json {
  let inp : Map[String, Json] = Map([])
  if u.input_tokens.uncached is Some(v) {
    inp["uncached"] = Json::number(v.to_double())
  }
  if u.input_tokens.total is Some(v) {
    inp["total"] = Json::number(v.to_double())
  }
  if u.input_tokens.cache_read is Some(v) {
    inp["cacheRead"] = Json::number(v.to_double())
  }
  if u.input_tokens.cache_write is Some(v) {
    inp["cacheWrite"] = Json::number(v.to_double())
  }
  let outp : Map[String, Json] = Map([])
  if u.output_tokens.total is Some(v) {
    outp["total"] = Json::number(v.to_double())
  }
  if u.output_tokens.text is Some(v) {
    outp["text"] = Json::number(v.to_double())
  }
  if u.output_tokens.reasoning is Some(v) {
    outp["reasoning"] = Json::number(v.to_double())
  }
  Json::object({
    "inputTokens": Json::object(inp),
    "outputTokens": Json::object(outp),
  })
}

///|
fn oai_tool_choice_from_json(j : Json?) -> @Ai.ToolChoice {
  match j {
    Some(String("auto")) => Auto
    Some(String("none")) => None_
    Some(String("required")) => Required
    Some(Object(m)) =>
      match m.get("tool") {
        Some(String(name)) => Named(name~)
        _ => Auto
      }
    _ => Auto
  }
}

///|
fn oai_toolkit_from_json(j : Json?) -> @Ai.Toolkit? {
  match j {
    Some(Array(arr)) if !arr.is_empty() => {
      let tools : Array[@Ai.Tool] = []
      for item in arr {
        match item {
          Object(m) => {
            let name = oai_opt_str(m, "name").unwrap_or("")
            let desc = oai_opt_str(m, "description")
            let schema = m.get("schema").unwrap_or(Json::object(Map([])))
            tools.push(
              @Ai.Tool::make(name, description?=desc, json_schema=schema),
            )
          }
          _ => ()
        }
      }
      Some(@Ai.Toolkit::make(tools[:]))
    }
    _ => None
  }
}

///|
fn oai_make_model(
  provider : String,
  client : @Http.HttpClient,
  model_name : String,
  temperature : Double?,
  max_tokens : Int32?,
) -> @Ai.HttpLanguageModel raise {
  match provider {
    "openai_compat" =>
      @Ai.HttpLanguageModel::openai(
        @Ai.OpenAiConfig::make(
          client~,
          api_key="sk-test",
          model=model_name,
          temperature?,
          max_tokens?,
          api_mode=ChatCompletions,
        ),
      )
    "openai_responses" =>
      @Ai.HttpLanguageModel::openai(
        @Ai.OpenAiConfig::make(
          client~,
          api_key="sk-test",
          model=model_name,
          temperature?,
          max_tokens?,
          api_mode=Responses,
        ),
      )
    "anthropic" =>
      @Ai.HttpLanguageModel::anthropic(
        @Ai.AnthropicConfig::make(
          client~,
          api_key="sk-ant-test",
          model=model_name,
          temperature?,
          max_tokens=max_tokens.unwrap_or(4096),
        ),
      )
    _ => fail("ai oracle: unknown provider \{provider}")
  }
}

///|
fn oai_canned_ok(provider : String, is_object : Bool) -> String {
  let text = if is_object {
    "{\\\"name\\\":\\\"Ada\\\",\\\"age\\\":36}"
  } else {
    "ok"
  }
  match provider {
    "openai_compat" =>
      "{\"id\":\"c1\",\"model\":\"gpt-4o\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"\{text}\"},\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":1}}"
    "openai_responses" =>
      "{\"id\":\"r1\",\"model\":\"gpt-4o\",\"status\":\"completed\",\"output\":[{\"type\":\"message\",\"content\":[{\"type\":\"output_text\",\"text\":\"\{text}\"}]}],\"usage\":{\"input_tokens\":1,\"output_tokens\":1}}"
    _ =>
      "{\"id\":\"m1\",\"model\":\"claude-sonnet-4-5\",\"content\":[{\"type\":\"text\",\"text\":\"\{text}\"}],\"stop_reason\":\"end_turn\",\"usage\":{\"input_tokens\":1,\"output_tokens\":1}}"
  }
}

///|
fn oai_canned_sse(provider : String) -> Array[String] {
  match provider {
    "openai_compat" =>
      [
        "data: {\"id\":\"s1\",\"model\":\"gpt-4o\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"hi\"},\"finish_reason\":\"stop\"}]}\n\n",
        "data: [DONE]\n\n",
      ]
    "openai_responses" =>
      [
        "event: response.created\ndata: {\"type\":\"response.created\",\"response\":{\"id\":\"r1\",\"model\":\"gpt-4o\"}}\n\n",
        "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"id\":\"r1\",\"usage\":{\"input_tokens\":1,\"output_tokens\":1}}}\n\n",
      ]
    _ =>
      [
        "event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"m1\",\"model\":\"claude-sonnet-4-5\",\"usage\":{\"input_tokens\":1}}}\n\n",
        "event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":1}}\n\n",
        "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n",
      ]
  }
}

///|
async fn oai_run_provider_req(input : Json) -> Json {
  guard input is Object(o) else {
    fail("ai oracle provider_req: expected object")
  }
  let provider = oai_str(o, "provider")
  let model_name = oai_str(o, "model")
  let kind = oai_str(o, "kind")
  let temperature = oai_opt_double(o, "temperature")
  let max_tokens = oai_opt_int32(o, "maxTokens")
  let prompt = match o.get("prompt") {
    Some(p) => @Ai.Prompt::from_json(p).unwrap_or(@Ai.Prompt::empty())
    None => @Ai.Prompt::empty()
  }
  let toolkit = oai_toolkit_from_json(o.get("tools"))
  let tool_choice = oai_tool_choice_from_json(o.get("toolChoice"))
  let captured_method : Ref[String] = { val: "", }
  let captured_path : Ref[String] = { val: "", }
  let captured_body : Ref[Json] = { val: Json::null(), }

  let client = @Http.HttpClient::make(async fn(req, _scope) {
    captured_method.val = req.http_method.to_string()
    captured_path.val = oai_url_path(req.url)
    match req.body.to_bytes() {
      Success(bytes) => {
        let s = @utf8.decode(bytes) catch { _ => "" }
        captured_body.val = @json.parse(s) catch { _ => Json::null() }
      }
      _ => ()
    }
    if kind == "stream_text" {
      let chunks = oai_canned_sse(provider)
      let bytes_chunks = chunks.map(c => @utf8.encode(c))
      let stream : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_array(
        bytes_chunks[:],
      )
      Success(
        @Http.HttpClientResponse::make(
          req,
          200,
          headers=@Http.Headers::empty().set(
            "content-type", "text/event-stream",
          ),
          body=@Http.HttpBody::stream(stream, content_type="text/event-stream"),
        ),
      )
    } else {
      let body_str = oai_canned_ok(provider, kind == "generate_object")
      Success(
        @Http.HttpClientResponse::make(
          req,
          200,
          headers=@Http.Headers::empty().set("content-type", "application/json"),
          body=@Http.HttpBody::text(body_str, content_type="application/json"),
        ),
      )
    }
  })

  let model = oai_make_model(
    provider, client, model_name, temperature, max_tokens,
  )
  match kind {
    "generate_text" => {
      let _ = model.generate_text(
        @Ai.GenerateOptions::make(
          prompt~,
          toolkit?,
          tool_choice~,
          disable_tool_call_resolution=true,
        ),
      )
    }
    "generate_object" => {
      let schema = o.get("schema").unwrap_or(Json::object(Map([])))
      let object_name = oai_opt_str(o, "objectName")
      let _ = model.generate_object(
        @Ai.GenerateOptions::make(prompt~, schema~, object_name?),
      )
    }
    "stream_text" => {
      let _ = model
        .stream_text(@Ai.GenerateOptions::make(prompt~))
        .run_collect()
    }
    _ => fail("ai oracle provider_req: unknown kind \{kind}")
  }

  Json::object({
    "method": Json::string(captured_method.val),
    "path": Json::string(captured_path.val),
    "body": captured_body.val,
  })
}

///|
async fn oai_run_provider_resp(input : Json) -> Json {
  guard input is Object(o) else {
    fail("ai oracle provider_resp: expected object")
  }
  let provider = oai_str(o, "provider")
  let kind = oai_str(o, "kind")
  let response_body = oai_str(o, "responseBody")
  let client = @Http.HttpClient::make(fn(req, _scope) {
    Success(
      @Http.HttpClientResponse::make(
        req,
        200,
        headers=@Http.Headers::empty().set("content-type", "application/json"),
        body=@Http.HttpBody::text(
          response_body,
          content_type="application/json",
        ),
      ),
    )
  })
  let model_name = if provider == "anthropic" {
    "claude-sonnet-4-5"
  } else {
    "gpt-4o"
  }
  let model = oai_make_model(provider, client, model_name, None, None)
  if kind == "generate_object" {
    let schema = Json::object({
      "type": Json::string("object"),
      "properties": Json::object({
        "name": Json::object({ "type": Json::string("string") }),
        "age": Json::object({ "type": Json::string("number") }),
      }),
      "required": Json::array([Json::string("name"), Json::string("age")]),
      "additionalProperties": Json::boolean(false),
    })
    let resp = model.generate_object(
      @Ai.GenerateOptions::make(
        prompt=@Ai.Prompt::make("p"),
        schema~,
        object_name="Person",
      ),
    )
    return Json::object({
      "value": resp.value.unwrap_or(Json::null()),
      "finishReason": Json::string(oai_finish_reason_str(resp.finish_reason())),
      "usage": oai_usage_json(resp.usage()),
    })
  }
  let resp = model.generate_text(
    @Ai.GenerateOptions::make(
      prompt=@Ai.Prompt::make("p"),
      disable_tool_call_resolution=true,
    ),
  )
  let tcs : Array[Json] = []
  for tc in resp.tool_calls() {
    match tc {
      ToolCall(id~, name~, params~, ..) =>
        tcs.push(
          Json::object({
            "id": Json::string(id),
            "name": Json::string(name),
            "params": params,
          }),
        )
      _ => ()
    }
  }
  let out : Map[String, Json] = {
    "text": Json::string(resp.text()),
    "finishReason": Json::string(oai_finish_reason_str(resp.finish_reason())),
    "usage": oai_usage_json(resp.usage()),
    "toolCalls": Json::array(tcs),
  }
  if provider == "anthropic" {
    out["reasoningText"] = match resp.reasoning_text() {
      Some(r) => Json::string(r)
      None => Json::null()
    }
  }
  Json::object(out)
}

///|
async fn oai_run_provider_sse(input : Json) -> Json {
  guard input is Object(o) else {
    fail("ai oracle provider_sse: expected object")
  }
  let provider = oai_str(o, "provider")
  let chunks : Array[Bytes] = []
  match o.get("chunks") {
    Some(Array(arr)) =>
      for c in arr {
        if c is String(s) {
          chunks.push(@utf8.encode(s))
        }
      }
    _ => ()
  }
  let client = @Http.HttpClient::make(fn(req, _scope) {
    let stream : @Stream.Stream[Bytes, @Http.HttpBodyError] = @Stream.Stream::from_array(
      chunks[:],
    )
    Success(
      @Http.HttpClientResponse::make(
        req,
        200,
        headers=@Http.Headers::empty().set("content-type", "text/event-stream"),
        body=@Http.HttpBody::stream(stream, content_type="text/event-stream"),
      ),
    )
  })
  let model_name = if provider == "anthropic" {
    "claude-sonnet-4-5"
  } else {
    "gpt-4o"
  }
  let model = oai_make_model(provider, client, model_name, None, None)
  let sb = StringBuilder()
  let mut meta_id : String? = None
  let mut meta_model : String? = None
  let mut finish_reason : String? = None
  let mut usage : @Ai.Usage? = None
  match
    model
    .stream_text(@Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("hi")))
    .run_collect() {
    Success(parts) =>
      for p in parts {
        match p {
          ResponseMetadata(id~, model_id~, ..) => {
            meta_id = id
            meta_model = model_id
          }
          TextDelta(delta~, ..) => sb.write_string(delta)
          Finish(reason~, usage=u, ..) => {
            finish_reason = Some(oai_finish_reason_str(reason))
            usage = Some(u)
          }
          _ => ()
        }
      }
    _ => fail("ai oracle provider_sse: stream failed")
  }
  Json::object({
    "text": Json::string(sb.to_string()),
    "metadataId": match meta_id {
      Some(s) => Json::string(s)
      None => Json::null()
    },
    "metadataModel": match meta_model {
      Some(s) => Json::string(s)
      None => Json::null()
    },
    "finishReason": match finish_reason {
      Some(s) => Json::string(s)
      None => Json::null()
    },
    "usage": match usage {
      Some(u) => oai_usage_json(u)
      None => Json::null()
    },
  })
}

///|
async fn oai_run_provider_err(input : Json) -> Json {
  guard input is Object(o) else {
    fail("ai oracle provider_err: expected object")
  }
  let provider = oai_str(o, "provider")
  let status = oai_opt_int32(o, "status").unwrap_or(500)
  let body = oai_str(o, "body")
  let mut hdrs = @Http.Headers::empty()
  match o.get("headers") {
    Some(Object(hm)) =>
      for kv in hm {
        if kv.1 is String(v) {
          hdrs = hdrs.set(kv.0, v)
        }
      }
    _ => ()
  }
  let client = @Http.HttpClient::make(fn(req, _scope) {
    Success(
      @Http.HttpClientResponse::make(
        req,
        status,
        headers=hdrs,
        body=@Http.HttpBody::text(body, content_type="application/json"),
      ),
    )
  })
  let model_name = if provider == "anthropic" {
    "claude-sonnet-4-5"
  } else {
    "gpt-4o"
  }
  let model = oai_make_model(provider, client, model_name, None, None)
  try {
    let _ = model.generate_text(
      @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("hi")),
    )
    Json::object({ "reasonTag": Json::null(), "authKind": Json::null() })
  } catch {
    @Ai.AiError::Failed(reason~, ..) => {
      let auth_kind : Json = match reason {
        AuthenticationError(kind~, ..) => Json::string(kind.tag())
        _ => Json::null()
      }
      Json::object({
        "reasonTag": Json::string(reason.tag()),
        "authKind": auth_kind,
      })
    }
  }
}

///|
fn oai_prompt_to_norm_json(p : @Ai.Prompt) -> Json {
  Json::array(
    p.content.map(m => {
      match m {
        System(content~, ..) =>
          Json::object({
            "role": Json::string("system"),
            "content": Json::string(content),
          })
        User(content~, ..) | Assistant(content~, ..) | Tool(content~, ..) =>
          Json::object({
            "role": Json::string(m.role()),
            "content": Json::array(
              content.map(part => {
                match part {
                  Text(text~, ..) =>
                    Json::object({
                      "type": Json::string("text"),
                      "text": Json::string(text),
                    })
                  Reasoning(text~, ..) =>
                    Json::object({
                      "type": Json::string("reasoning"),
                      "text": Json::string(text),
                    })
                  ToolCall(id~, name~, params~, ..) =>
                    Json::object({
                      "type": Json::string("tool-call"),
                      "id": Json::string(id),
                      "name": Json::string(name),
                      "params": params,
                    })
                  ToolResult(id~, name~, is_failure~, result~, ..) =>
                    Json::object({
                      "type": Json::string("tool-result"),
                      "id": Json::string(id),
                      "name": Json::string(name),
                      "isFailure": Json::boolean(is_failure),
                      "result": result,
                    })
                  _ => Json::object({ "type": Json::string("other") })
                }
              }),
            ),
          })
      }
    }),
  )
}

///|
fn oai_run_prompt_op(input : Json) -> Json raise {
  guard input is Object(o) else { fail("ai oracle prompt_op: expected object") }
  let op = oai_str(o, "op")
  let has_sys = match o.get("hasSys") {
    Some(True) => true
    _ => false
  }
  let arg = oai_opt_str(o, "arg").unwrap_or("")
  let base = if has_sys {
    @Ai.Prompt::from_messages([
      @Ai.system_message(content="sys1"),
      @Ai.user_message_text("u1"),
    ])
  } else {
    @Ai.Prompt::from_messages([@Ai.user_message_text("u1")])
  }
  let res = match op {
    "setSystem" => base.set_system(arg)
    "prependSystem" => base.prepend_system(arg)
    "appendSystem" => base.append_system(arg)
    "concat" => base.concat(@Ai.Prompt::make(arg))
    "concatEmptyLeft" => @Ai.Prompt::empty().concat(@Ai.Prompt::make(arg))
    "concatEmptyRight" => base.concat(@Ai.Prompt::empty())
    _ => fail("ai oracle prompt_op: unknown op \{op}")
  }
  oai_prompt_to_norm_json(res)
}

///|
fn oai_run_prompt_from_response_parts() -> Json {
  let parts : Array[@Ai.ResponsePart] = [
    @Ai.reasoning_response(text="think"),
    @Ai.text_response(text="answer"),
    @Ai.tool_call_response(
      id="c1",
      name="add",
      params=Json::object({ "a": Json::number(1.0), "b": Json::number(2.0) }),
    ),
    @Ai.tool_result_response(
      id="c1",
      name="add",
      is_failure=false,
      result=Json::number(3.0),
    ),
  ]
  oai_prompt_to_norm_json(@Ai.Prompt::from_response_parts(parts[:]))
}

///|
fn oai_run_chat_roundtrip(input : Json) -> Json raise {
  guard input is Object(o) else {
    fail("ai oracle chat_roundtrip: expected object")
  }
  let msgs = o.get("messages").unwrap_or(Json::array([]))
  let effect_json = oai_str(o, "effectJson")
  let prompt = @Ai.Prompt::from_json(msgs).unwrap_or(@Ai.Prompt::empty())
  let chat = @Ai.Chat::from_prompt(prompt)
  let exported = chat.to_json()
  let restored_ours = @Ai.Chat::from_json(exported)
  let restored_effect = @Ai.Chat::from_json(effect_json)
  let ours_norm = oai_prompt_to_norm_json(restored_ours.history())
  let eff_norm = oai_prompt_to_norm_json(restored_effect.history())
  assert_eq(ours_norm, eff_norm)
  ours_norm
}

///|
fn oai_run_reason_from_http_status(input : Json) -> Json raise {
  guard input is Object(o) else { fail("ai oracle: expected object") }
  let status = oai_opt_int32(o, "status").unwrap_or(500)
  let reason = @Ai.reason_from_http_status(status)
  let kind : Json = match reason {
    AuthenticationError(kind~, ..) => Json::string(kind.tag())
    _ => Json::null()
  }
  Json::object({ "tag": Json::string(reason.tag()), "kind": kind })
}

///|
fn oai_run_build_error_description(input : Json) -> Json raise {
  guard input is Object(o) else { fail("ai oracle: expected object") }
  let status = oai_opt_int32(o, "status").unwrap_or(500)
  let message = oai_opt_str(o, "message")
  let operation = oai_str(o, "method")
  let url = oai_str(o, "url")
  let error_code = oai_opt_str(o, "errorCode")
  let error_type = oai_opt_str(o, "errorType")
  let request_id = oai_opt_str(o, "requestId")
  let body = oai_opt_str(o, "body")
  Json::string(
    @Ai.build_error_description(
      status,
      message?,
      operation~,
      url~,
      error_code?,
      error_type?,
      request_id?,
      body?,
    ),
  )
}

///|
async test "oracle ai: live Effect 4.2.0 AI SDK and HTTP providers match Effect" {
  let doc = @json.parse(oracle_ai_fixture)
  guard doc is Object(top) && top.get("cases") is Some(Array(cases)) else {
    fail("ai oracle: malformed fixture")
  }
  let async_results : Map[String, Json] = Map([])
  for c in cases {
    guard c is Object(obj) &&
      obj.get("id") is Some(String(id)) &&
      obj.get("op") is Some(String(op)) else {
      continue
    }
    let input = obj.get("in").unwrap_or(Json::null())
    match op {
      "provider_req" =>
        async_results[id] = oai_run_provider_req(input) catch {
          _ => Json::object({ "raised": Json::boolean(true) })
        }
      "provider_resp" =>
        async_results[id] = oai_run_provider_resp(input) catch {
          _ => Json::object({ "raised": Json::boolean(true) })
        }
      "provider_sse" =>
        async_results[id] = oai_run_provider_sse(input) catch {
          _ => Json::object({ "raised": Json::boolean(true) })
        }
      "provider_err" =>
        async_results[id] = oai_run_provider_err(input) catch {
          _ => Json::object({ "raised": Json::boolean(true) })
        }
      _ => ()
    }
  }
  // Map case index / op+in back to id for async ops
  let async_by_key : Map[String, Json] = Map([])
  for c in cases {
    guard c is Object(obj) &&
      obj.get("id") is Some(String(id)) &&
      obj.get("op") is Some(String(op)) else {
      continue
    }
    if async_results.get(id) is Some(res) {
      let input = obj.get("in").unwrap_or(Json::null())
      async_by_key["\{op}:\{input.stringify()}"] = res
    }
  }
  oracle_check("ai", oracle_ai_fixture, oracle_ai_allowlist, (op, input) => {
    match op {
      "provider_req" | "provider_resp" | "provider_sse" | "provider_err" =>
        async_by_key
        .get("\{op}:\{input.stringify()}")
        .unwrap_or(Json::string("missing async result"))
      "default_codec_transformer" =>
        @Ai.LanguageModel::default_codec_transformer(input)
      "to_codec_openai" => @Ai.to_codec_openai(input)
      "to_codec_anthropic" => @Ai.to_codec_anthropic(input)
      "prompt_op" => oai_run_prompt_op(input)
      "prompt_from_response_parts" => oai_run_prompt_from_response_parts()
      "chat_roundtrip" => oai_run_chat_roundtrip(input)
      "reason_from_http_status" => oai_run_reason_from_http_status(input)
      "build_error_description" => oai_run_build_error_description(input)
      _ => fail("ai oracle: unknown op \{op}")
    }
  })
}
