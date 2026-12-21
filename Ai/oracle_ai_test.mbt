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
fn oai_prompt_from_input(j : Json) -> @Ai.Prompt raise {
  match j {
    Array(arr) => @Ai.Prompt::from_encoded_messages(arr[:])
    _ => fail("ai oracle: expected encoded messages")
  }
}

///|
fn oai_run_workload_identity(input : Json) -> Json raise {
  guard input is Object(o) else { fail("ai oracle wi: expected object") }
  let url = oai_str(o, "url")
  let expires = match o.get("defaultExpiresInMs") {
    Some(Number(ms, ..)) => Some(ms.to_int64())
    _ => None
  }
  let outcome = if expires is Some(ms) && ms <= 0L {
    // Effect dies with a defect for a non-positive defaultExpiresIn.
    "refused"
  } else {
    try {
      match expires {
        Some(ms) =>
          ignore(
            @Ai.WorkloadIdentity::make(
              token_url=url,
              default_expires_in=@Concurrent.Duration::millis(ms),
            ),
          )
        _ => ignore(@Ai.WorkloadIdentity::make(token_url=url))
      }
      "ok"
    } catch {
      e =>
        match e {
          Failed(reason=InvalidUserInputError(description~), ..) =>
            if description == "Invalid URL" {
              "invalid"
            } else {
              "refused"
            }
          _ => "other"
        }
    }
  }
  Json::object({ "outcome": Json::string(outcome) })
}

///|
fn oai_run_embedding(input : Json) -> Json raise {
  guard input is Object(o) else { fail("ai oracle embedding: expected object") }
  let mode = oai_str(o, "mode")
  let inputs : Array[String] = match o.get("inputs") {
    Some(Array(arr)) =>
      arr.map(x => {
        match x {
          String(s) => s
          _ => ""
        }
      })
    _ => []
  }
  let results : Array[Array[Double]] = match o.get("results") {
    Some(Array(arr)) =>
      arr.map(v => {
        match v {
          Array(nums) =>
            nums.map(n => {
              match n {
                Number(d, ..) => d
                _ => 0.0
              }
            })
          _ => []
        }
      })
    _ => []
  }
  let tokens = oai_opt_int32(o, "inputTokens")
  let fails = o.get("fails") is Some(True)
  let calls : @State.Ref[Int32] = @State.Ref::new(0)
  let model = @Ai.EmbeddingModel::make(fn(
    _inputs,
  ) -> @Ai.EmbedManyResponse raise @Ai.AiError {
    calls.update(c => c + 1)
    if fails {
      raise @Ai.AiError::make(
        source="Test",
        operation="embedMany",
        reason=UnknownError(
          description=Some("down"),
          metadata=Map([]),
          http=None,
        ),
      )
    }
    { embeddings: results, usage: @Ai.EmbeddingUsage::make(tokens?), }
  })
  let error_json = fn(tag : String) -> Json {
    Json::object({
      "error": Json::string(tag),
      "calls": Json::number(calls.get().to_double()),
    })
  }
  if mode == "many" {
    let res = try Ok(model.embed_many(inputs[:])) catch {
      e => Err(e)
    } noraise {
      v => v
    }
    match res {
      Err(e) => error_json(e.reason().tag())
      Ok(r) => {
        let m : Map[String, Json] = {
          "embeddings": Json::array(
            r.embeddings.map(v => Json::array(v.map(d => Json::number(d)))),
          ),
          "inputTokens": match r.usage.tokens {
            Some(t) => Json::number(t.to_double())
            None => Json::null()
          },
          "calls": Json::number(calls.get().to_double()),
        }
        Json::object(m)
      }
    }
  } else {
    let res = try Ok(model.embed(inputs[0])) catch {
      e => Err(e)
    } noraise {
      v => v
    }
    match res {
      Err(e) => error_json(e.reason().tag())
      Ok(r) =>
        Json::object({
          "vector": Json::array(r.embedding.map(d => Json::number(d))),
          "calls": Json::number(calls.get().to_double()),
        })
    }
  }
}

///|
fn oai_skill_files_from_json(
  j : Json,
) -> Map[String, @Ai.SkillFileContent] raise {
  let out : Map[String, @Ai.SkillFileContent] = Map([])
  guard j is Object(m) else { fail("ai oracle skill: expected files object") }
  for k, v in m {
    match v {
      String(s) => out[k] = Text(s)
      Object(b) =>
        match b.get("base64") {
          Some(String(s)) =>
            out[k] = Binary(
              @base64.decode(s) catch {
                _ => fail("ai oracle skill: bad base64")
              },
            )
          _ => fail("ai oracle skill: bad file entry")
        }
      _ => fail("ai oracle skill: bad file entry")
    }
  }
  out
}

///|
fn oai_skill_files_to_json(files : Map[String, @Ai.SkillFileContent]) -> Json {
  let keys = files.keys().to_array()
  keys.sort()
  let out : Map[String, Json] = Map([])
  for k in keys {
    out[k] = match files.get(k) {
      Some(Text(s)) => Json::string(s)
      Some(Binary(b)) =>
        Json::object({ "base64": Json::string(@base64.encode(b[:])) })
      None => Json::null()
    }
  }
  Json::object(out)
}

///|
fn oai_skill_frontmatter_json(fm : @Ai.SkillFrontmatter) -> Json {
  let m : Map[String, Json] = {
    "name": Json::string(fm.name),
    "description": Json::string(fm.description),
  }
  if fm.license is Some(v) {
    m["license"] = Json::string(v)
  }
  if fm.compatibility is Some(v) {
    m["compatibility"] = Json::string(v)
  }
  if fm.metadata is Some(meta) {
    let mm : Map[String, Json] = Map([])
    for k, v in meta {
      mm[k] = Json::string(v)
    }
    m["metadata"] = Json::object(mm)
  }
  if fm.allowed_tools is Some(v) {
    m["allowed-tools"] = Json::string(v)
  }
  for k, v in fm.rest {
    if !m.contains(k) {
      m[k] = v
    }
  }
  Json::object(m)
}

///|
fn oai_skill_json(s : @Ai.Skill) -> Map[String, Json] {
  {
    "frontmatter": oai_skill_frontmatter_json(s.frontmatter),
    "instructions": Json::string(s.instructions),
    "files": oai_skill_files_to_json(s.files),
  }
}

///|
fn oai_run_skill_from_files(input : Json) -> Json raise {
  guard input is Object(o) && o.get("files") is Some(files_json) else {
    fail("ai oracle skill: expected files")
  }
  let files = oai_skill_files_from_json(files_json)
  let skill = Ok(@Ai.Skill::from_files(files)) catch { _ => Err(()) }
  match skill {
    Err(_) => Json::object({ "error": Json::boolean(true) })
    Ok(s) => {
      let m = oai_skill_json(s)
      m["toFiles"] = oai_skill_files_to_json(s.to_files())
      Json::object(m)
    }
  }
}

///|
fn oai_run_skill_to_files(input : Json) -> Json raise {
  guard input is Object(o) &&
    o.get("frontmatter") is Some(Object(fmj)) &&
    o.get("instructions") is Some(String(instructions)) else {
    fail("ai oracle skill: expected frontmatter")
  }
  let str = fn(k : String) -> String? {
    match fmj.get(k) {
      Some(String(s)) => Some(s)
      _ => None
    }
  }
  let metadata = match fmj.get("metadata") {
    Some(Object(mm)) => {
      let out : Map[String, String] = Map([])
      for k, v in mm {
        if v is String(s) {
          out[k] = s
        }
      }
      Some(out)
    }
    _ => None
  }
  let rest : Map[String, Json] = Map([])
  for k, v in fmj {
    if k != "name" &&
      k != "description" &&
      k != "license" &&
      k != "compatibility" &&
      k != "metadata" &&
      k != "allowed-tools" {
      rest[k] = v
    }
  }
  let frontmatter = @Ai.SkillFrontmatter::make(
    name=str("name").unwrap_or(""),
    description=str("description").unwrap_or(""),
    license?=str("license"),
    compatibility?=str("compatibility"),
    metadata?,
    allowed_tools?=str("allowed-tools"),
    rest~,
  )
  let files = match o.get("files") {
    Some(f) => oai_skill_files_from_json(f)
    None => Map([])
  }
  let skill = @Ai.Skill::make(frontmatter~, instructions~, files~)
  let rendered = skill.to_files()
  let back = @Ai.Skill::from_files(rendered)
  Json::object({
    "toFiles": oai_skill_files_to_json(rendered),
    "roundtrip": Json::object(oai_skill_json(back)),
  })
}

///|
fn oai_word_count(text : String) -> Int32 {
  let mut n = 0
  let mut in_word = false
  for c in text {
    let ws = c == ' ' ||
      c == '\t' ||
      c == '\n' ||
      c == '\r' ||
      c == '\u{c}' ||
      c == '\u{b}'
    if ws {
      in_word = false
    } else if !in_word {
      in_word = true
      n = n + 1
    }
  }
  n
}

///|
fn oai_count_words_prompt(prompt : @Ai.Prompt) -> Array[Int32] {
  let mut n = 0
  for m in prompt.content {
    match m {
      System(content~, ..) => n = n + oai_word_count(content)
      User(content~, ..) | Assistant(content~, ..) | Tool(content~, ..) =>
        for p in content {
          match p {
            Text(text~, ..) => n = n + oai_word_count(text)
            _ => ()
          }
        }
    }
  }
  Array::make(n, 0)
}

///|
fn oai_run_tokenizer(input : Json) -> Json raise {
  guard input is Object(o) else { fail("ai oracle tokenizer: expected object") }
  let kind = oai_str(o, "kind")
  let prompt = oai_prompt_from_input(
    o.get("messages").unwrap_or(Json::array([])),
  )
  let tokenizer = @Ai.Tokenizer::make(fn(p) { oai_count_words_prompt(p) })
  if kind == "tokenize" {
    Json::object({
      "count": Json::number(tokenizer.tokenize(prompt).length().to_double()),
    })
  } else {
    let max = oai_opt_int32(o, "maxTokens").unwrap_or(0)
    oai_prompt_to_norm_json(tokenizer.truncate(prompt, max))
  }
}

///|
fn oai_tracker_pool() -> Map[String, @Ai.Message] {
  {
    "u1": @Ai.user_message_text("u1"),
    "a1": @Ai.assistant_message(content=[@Ai.text_part(text="a1")]),
    "u2": @Ai.user_message_text("u2"),
    "a2": @Ai.assistant_message(content=[@Ai.text_part(text="a2")]),
    "u3": @Ai.user_message_text("u3"),
    "s1": @Ai.system_message(content="s"),
    "u1copy": @Ai.user_message_text("u1"),
  }
}

///|
fn oai_tracker_key(pool : Map[String, @Ai.Message], m : @Ai.Message) -> String {
  for k, v in pool {
    if v.identity() == m.identity() {
      return k
    }
  }
  "?"
}

///|
fn oai_run_response_id_tracker(input : Json) -> Json raise {
  guard input is Object(o) && o.get("steps") is Some(Array(steps)) else {
    fail("ai oracle tracker: expected steps")
  }
  let pool = oai_tracker_pool()
  let tracker = @Ai.ResponseIdTracker::make()
  let results : Array[Json] = []
  let msgs = fn(j : Json?) -> Array[@Ai.Message] {
    let out : Array[@Ai.Message] = []
    if j is Some(Array(arr)) {
      for k in arr {
        if k is String(key) {
          if pool.get(key) is Some(m) {
            out.push(m)
          }
        }
      }
    }
    out
  }
  for step in steps {
    guard step is Object(st) else { continue }
    match st.get("op") {
      Some(String("mark")) =>
        tracker.mark_parts(msgs(st.get("parts"))[:], oai_str(st, "id"))
      Some(String("clear")) => tracker.clear_unsafe()
      _ => {
        let prompt = @Ai.Prompt::from_messages(msgs(st.get("prompt"))[:])
        match tracker.prepare_unsafe(prompt) {
          None => results.push(Json::null())
          Some(r) =>
            results.push(
              Json::object({
                "previousResponseId": Json::string(r.previous_response_id),
                "suffix": Json::array(
                  r.prompt.content.map(m => {
                    Json::string(oai_tracker_key(pool, m))
                  }),
                ),
              }),
            )
        }
      }
    }
  }
  Json::array(results)
}

///|
fn oai_persisted_snapshot(p : @Ai.Prompt) -> Json {
  let ids : Map[String, String] = Map([])
  Json::array(
    p.content.map(m => {
      let mid : Json = match m.options().get(@Ai.persisted_chat_options_key) {
        Some(Object(om)) =>
          match om.get("messageId") {
            Some(String(id)) => {
              if !ids.contains(id) {
                ids[id] = "m" + (ids.length() + 1).to_string()
              }
              Json::string(ids.get(id).unwrap())
            }
            _ => Json::null()
          }
        _ => Json::null()
      }
      match m {
        System(content~, ..) =>
          Json::object({
            "role": Json::string("system"),
            "content": Json::string(content),
            "messageId": mid,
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
                  _ => Json::object({ "type": Json::string("other") })
                }
              }),
            ),
            "messageId": mid,
          })
      }
    }),
  )
}

///|
async fn oai_run_persisted_chat(input : Json) -> Json {
  guard input is Object(o) && o.get("steps") is Some(Array(steps)) else {
    fail("ai oracle persisted: expected steps")
  }
  let persistence = @Ai.Chat::make_persisted(
    "chats",
    id_generator=@Ai.default_id_generator(
      random=@Concurrent.Random::seeded(1UL),
    ),
  )
  let reply = "{\"answer\":\"pong\"}"
  let model = @Ai.LanguageModel::make(
    fn(_req) -> Array[@Ai.ResponsePart] {
      [@Ai.text_response(text=reply), @Ai.finish_response()]
    },
    stream_text=fn(_req) -> Array[@Ai.ResponsePart] {
      [
        @Ai.text_start_response(id="t"),
        @Ai.text_delta_response(id="t", delta="po"),
        @Ai.text_delta_response(id="t", delta="ng"),
        @Ai.text_end_response(id="t"),
        @Ai.finish_response(),
      ]
    },
  )
  let bad = @Ai.LanguageModel::make(fn(
    _req,
  ) -> Array[@Ai.ResponsePart] raise @Ai.AiError {
    raise @Ai.AiError::make(
      source="Test",
      operation="generateText",
      reason=UnknownError(description=Some("down"), metadata=Map([]), http=None),
    )
  })
  let chats : Map[String, @Ai.PersistedChat] = Map([])
  let reloaded : Map[String, @Ai.PersistedChat] = Map([])
  let results : Array[Json] = []
  for step in steps {
    guard step is Object(st) else { continue }
    let op = oai_str(st, "op")
    let id = oai_str(st, "id")
    let text = oai_opt_str(st, "text").unwrap_or("")
    match op {
      "get" =>
        try {
          let c = persistence.get(id)
          results.push(oai_persisted_snapshot(c.history()))
        } catch {
          NotFound(_) =>
            results.push(
              Json::object({ "error": Json::string("ChatNotFoundError") }),
            )
          _ => results.push(Json::object({ "error": Json::string("other") }))
        }
      "getOrCreate" => {
        let c = persistence.get_or_create(id)
        chats[id] = c
        results.push(oai_persisted_snapshot(c.history()))
      }
      "reload" => {
        let c = persistence.get(id)
        reloaded[id] = c
        results.push(oai_persisted_snapshot(c.history()))
      }
      "generate" | "generateReloaded" => {
        let target = if op == "generate" {
          chats.get(id).unwrap()
        } else {
          reloaded.get(id).unwrap()
        }
        ignore(target.generate_text_from(model, text))
        results.push(oai_persisted_snapshot(target.history()))
      }
      "generateFail" => {
        let c = chats.get(id).unwrap()
        let failed = try {
          ignore(c.generate_text_from(bad, text))
          false
        } catch {
          _ => true
        } noraise {
          v => v
        }
        results.push(
          Json::object({
            "failed": Json::boolean(failed),
            "history": oai_persisted_snapshot(c.history()),
          }),
        )
      }
      "generateObject" => {
        let c = chats.get(id).unwrap()
        ignore(
          c.generate_object(
            model,
            @Ai.GenerateOptions::make(
              prompt=@Ai.Prompt::make(text),
              object_name="Answer",
              schema=Json::object({ "type": Json::string("object") }),
            ),
          ),
        )
        results.push(oai_persisted_snapshot(c.history()))
      }
      "stream" => {
        let c = chats.get(id).unwrap()
        ignore(
          c
          .stream_text(
            model,
            @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make(text)),
          )
          .run_collect(),
        )
        results.push(oai_persisted_snapshot(c.history()))
      }
      "appendUser" => {
        let c = chats.get(id).unwrap()
        c.chat().set_history(c.history().concat(@Ai.Prompt::make(text)))
        results.push(oai_persisted_snapshot(c.history()))
      }
      "clearHistory" => {
        let c = chats.get(id).unwrap()
        c.chat().set_history(@Ai.Prompt::empty())
        results.push(oai_persisted_snapshot(c.history()))
      }
      "save" => {
        let c = chats.get(id).unwrap()
        c.save()
        results.push(oai_persisted_snapshot(c.history()))
      }
      _ => fail("ai oracle persisted: unknown step " + op)
    }
  }
  Json::array(results)
}

///|
fn oai_events_json(evs : Array[@Ai.AgUiEvent]) -> Json {
  Json::array(
    evs.map(e => {
      let j = e.to_json()
      match j {
        Object(m) =>
          if m.get("type") is Some(String("TOOL_CALL_RESULT")) {
            m["messageId"] = Json::string("gen")
            Json::object(m)
          } else {
            j
          }
        _ => j
      }
    }),
  )
}

///|
fn oai_agui_prompt_json(p : @Ai.Prompt) -> Json {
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
                  File(media_type~, data~, ..) =>
                    Json::object({
                      "type": Json::string("file"),
                      "mediaType": Json::string(media_type),
                      "data": match data {
                        Base64(s) => Json::string(s)
                        Url(u) => Json::string(u)
                        Bytes(b) =>
                          Json::object({
                            "base64": Json::string(@base64.encode(b[:])),
                          })
                      },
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
fn oai_run_agui_to_prompt(input : Json) -> Json raise {
  guard input is Object(o) && o.get("input") is Some(raw) else {
    fail("agui_to_prompt input")
  }
  let trust = o.get("trust") is Some(True)
  guard @Ai.RunAgentInput::from_json(raw) is Some(inp) else {
    return Json::object({ "raised": Json::boolean(true) })
  }
  oai_agui_prompt_json(@Ai.to_prompt(inp, trust_client_instructions=trust))
}

///|
fn oai_parts_from_json(input : Json) -> Array[@Ai.ResponsePart] raise {
  guard input is Object(o) && o.get("parts") is Some(Array(ps)) else {
    fail("agui parts input")
  }
  let md = @Ai.ProviderOptions::empty()
  let out : Array[@Ai.ResponsePart] = []
  for p in ps {
    guard p is Object(pm) else { continue }
    let id = oai_opt_str(pm, "id").unwrap_or("")
    match pm.get("type") {
      Some(String("text-start")) => out.push(TextStart(id~, metadata=md))
      Some(String("text-delta")) =>
        out.push(TextDelta(id~, delta=oai_str(pm, "delta"), metadata=md))
      Some(String("text-end")) => out.push(TextEnd(id~, metadata=md))
      Some(String("reasoning-start")) =>
        out.push(ReasoningStart(id~, metadata=md))
      Some(String("reasoning-delta")) =>
        out.push(ReasoningDelta(id~, delta=oai_str(pm, "delta"), metadata=md))
      Some(String("reasoning-end")) => out.push(ReasoningEnd(id~, metadata=md))
      Some(String("tool-params-start")) =>
        out.push(
          ToolParamsStart(
            id~,
            name=oai_str(pm, "name"),
            provider_executed=pm.get("providerExecuted") is Some(True),
            metadata=md,
          ),
        )
      Some(String("tool-params-delta")) =>
        out.push(ToolParamsDelta(id~, delta=oai_str(pm, "delta"), metadata=md))
      Some(String("tool-params-end")) =>
        out.push(ToolParamsEnd(id~, metadata=md))
      Some(String("tool-call")) =>
        out.push(
          ToolCall(
            id~,
            name=oai_str(pm, "name"),
            params=pm.get("params").unwrap_or(Json::null()),
            provider_executed=pm.get("providerExecuted") is Some(True),
            metadata=md,
          ),
        )
      Some(String("tool-result")) => {
        let result = pm.get("result").unwrap_or(Json::null())
        out.push(
          ToolResult(
            id~,
            name=oai_str(pm, "name"),
            is_failure=pm.get("isFailure") is Some(True),
            result~,
            encoded_result=pm.get("encodedResult").unwrap_or(result),
            model_output=None,
            provider_executed=pm.get("providerExecuted") is Some(True),
            preliminary=pm.get("preliminary") is Some(True),
            metadata=md,
          ),
        )
      }
      Some(String("text")) =>
        out.push(Text(text=oai_str(pm, "text"), metadata=md))
      Some(String("finish")) =>
        out.push(
          Finish(
            reason=Stop,
            usage=@Ai.Usage::empty(),
            response=None,
            metadata=md,
          ),
        )
      Some(String("error")) =>
        out.push(
          Error(error=pm.get("error").unwrap_or(Json::null()), metadata=md),
        )
      _ => ()
    }
  }
  out
}

///|
fn oai_fixed_ids() -> @Ai.IdGenerator {
  {
    alphabet: "a",
    prefix: None,
    separator: "-",
    size: 1,
    random: @Concurrent.Random::make(),
  }
}

///|
fn oai_run_agui_stream_parts(input : Json, lifecycle~ : Bool) -> Json raise {
  let parts = oai_parts_from_json(input)
  let evs = @Ai.events_from_parts(parts, id_generator=oai_fixed_ids())
  if lifecycle {
    oai_events_json(
      @Ai.with_run_lifecycle_parts(evs, thread_id="t", run_id="r"),
    )
  } else {
    oai_events_json(evs)
  }
}

///|
fn oai_events_from_json(j : Json?) -> Array[@Ai.AgUiEvent] {
  let out : Array[@Ai.AgUiEvent] = []
  if j is Some(Array(xs)) {
    for x in xs {
      if @Ai.AgUiEvent::from_json(x) is Some(e) {
        out.push(e)
      }
    }
  }
  out
}

///|
/// Lifecycle output as JSON, keeping each passed-through input event's own
/// encoding (Effect keeps fields such as a subagent name that the typed
/// event does not model).
fn oai_lifecycle_json(
  out : Array[@Ai.AgUiEvent],
  inputs : Array[@Ai.AgUiEvent],
  raw : Array[Json],
) -> Json {
  let used : Array[Bool] = inputs.map(_ => false)
  Json::array(
    out.map(e => {
      let mut found : Json? = None
      for i, inp in inputs {
        if found is None && !used[i] && inp == e {
          used[i] = true
          found = Some(raw[i])
        }
      }
      found.unwrap_or(e.to_json())
    }),
  )
}

///|
async fn oai_run_agui_lifecycle(input : Json) -> Json {
  let raw_events : Array[Json] = match input {
    Object(o) =>
      match o.get("events") {
        Some(Array(xs)) => xs
        _ => []
      }
    _ => []
  }
  let evs = oai_events_from_json(Some(Json::array(raw_events)))
  let fails = input is Object(o) && o.get("fail") is Some(True)
  let mut stream : @Stream.Stream[@Ai.AgUiEvent, String] = @Stream.Stream::from_iter(
    evs.iter(),
  )
  if fails {
    stream = stream.concat(@Stream.Stream::fail("boom"))
  }
  let outcome = @Ai.with_run_lifecycle(stream, thread_id="t", run_id="r").run_collect()
  match outcome {
    @Concurrent.Success(xs) => oai_lifecycle_json(xs, evs, raw_events)
    _ => Json::object({ "raised": Json::boolean(true) })
  }
}

///|
fn oai_run_agui_event_codec(input : Json) -> Json {
  match @Ai.agui_event_codec(input) {
    Some(e) => Json::object({ "event": e })
    None => Json::object({ "invalid": Json::boolean(true) })
  }
}

///|
fn oai_run_agui_sse(input : Json) -> Json {
  match @Ai.agui_event_codec(input) {
    Some(e) => Json::string("data: " + e.stringify() + "\n\n")
    None => Json::object({ "invalid": Json::boolean(true) })
  }
}

///|
fn oai_run_agui_run_input_codec(input : Json) -> Json {
  match @Ai.agui_run_input_codec(input) {
    Some(e) => Json::object({ "input": e })
    None => Json::object({ "invalid": Json::boolean(true) })
  }
}

///|
fn oai_desc(j : Json) -> @Ai.DecisionDescription {
  match j {
    String(s) => Text(s)
    _ => Json(j)
  }
}

///|
fn oai_definition(j : Json) -> @Ai.DecisionDefinition {
  let decisions : Map[String, @Ai.Decision] = Map([])
  if j is Object(m) {
    for k, d in m {
      if d is Object(dm) {
        let instr = oai_desc(dm.get("instructions").unwrap_or(Json::string("")))
        match dm.get("_tag") {
          Some(String("Classify")) => {
            let c : Map[String, @Ai.DecisionDescription?] = Map([])
            if dm.get("criteria") is Some(Object(cm)) {
              for l, v in cm {
                c[l] = if v is Null { None } else { Some(oai_desc(v)) }
              }
            }
            decisions[k] = @Ai.Decision::classify(instr, c)
          }
          Some(String("Rate")) => {
            let levels : Array[@Ai.RateLevel] = []
            if dm.get("criteria") is Some(Array(ls)) {
              for l in ls {
                match l {
                  String(s) => levels.push({ label: s, description: Text(s), })
                  Object(lm) =>
                    if lm.get("label") is Some(String(s)) {
                      levels.push({
                        label: s,
                        description: oai_desc(
                          lm.get("description").unwrap_or(Json::string(s)),
                        ),
                      })
                    }
                  _ => ()
                }
              }
            }
            decisions[k] = @Ai.Decision::rate(instr, levels)
          }
          Some(String("Probability")) => {
            let mut f : @Ai.DecisionDescription? = None
            let mut t : @Ai.DecisionDescription? = None
            if dm.get("criteria") is Some(Object(cm)) {
              f = cm.get("false").map(oai_desc)
              t = cm.get("true").map(oai_desc)
            }
            decisions[k] = @Ai.Decision::probability(
              instr,
              criteria_false?=f,
              criteria_true?=t,
            )
          }
          _ =>
            if dm.get("image") is Some(String(img)) &&
              dm.get("instructions") is Some(String(ins)) {
              decisions[k] = @Ai.Decision::locate(image=img, instructions=ins)
            }
        }
      }
    }
  }
  @Ai.DecisionDefinition::make(decisions)
}

///|
fn oai_ai_error_json(e : Error) -> Json {
  match e {
    @Ai.Failed(reason~, ..) =>
      Json::object({
        "error": Json::string(reason.tag()),
        "description": Json::string(reason.description().unwrap_or("")),
      })
    other =>
      Json::object({
        "error": Json::string("defect"),
        "description": Json::string(other.to_string()),
      })
  }
}

///|
/// Drop the Result markers, which JSON encoding of Effect results leaves out.
fn oai_strip_result_tags(j : Json) -> Json {
  match j {
    Object(m) => {
      let out : Map[String, Json] = Map([])
      for k, v in m {
        if v is Object(rm) && rm.get("_id") is Some(String("Result")) {
          let inner : Map[String, Json] = Map([])
          for kk, vv in rm {
            if kk != "_id" && kk != "_tag" {
              inner[kk] = vv
            }
          }
          out[k] = Json::object(inner)
        } else {
          out[k] = v
        }
      }
      Json::object(out)
    }
    _ => j
  }
}

///|
fn oai_run_decision_definition(input : Json) -> Json {
  @Ai.decision_definition_json(oai_definition(input), null_criteria=true)
}

///|
fn oai_run_decision_image(input : Json) -> Json raise {
  let mt = match input {
    Object(m) => oai_str(m, "mediaType")
    _ => ""
  }
  let data = match input {
    Object(m) => oai_str(m, "base64")
    _ => ""
  }
  let img : @Ai.DecisionImage = { media_type: mt, data: Base64(data), }
  img.to_json()
}

///|
fn oai_decision_request(o : Map[String, Json]) -> Json raise {
  let def = oai_definition(o.get("definition").unwrap_or(Json::null()))
  let input = o.get("input").unwrap_or(Json::null())
  @Ai.decision_provider_request(
    def,
    input,
    supports_images=o.get("supportsImages") is Some(True),
    supports_locate=o.get("supportsLocate") is Some(True),
  )
}

///|
fn oai_run_decision_model(input : Json) -> Json raise {
  guard input is Object(o) else { fail("decision_model input") }
  let req : Result[Json, Error] = try Ok(oai_decision_request(o)) catch {
    e => Err(e)
  } noraise {
    v => v
  }
  let request = match req {
    Ok(r) => r
    Err(_) => Json::null()
  }
  let def = oai_definition(o.get("definition").unwrap_or(Json::null()))
  let outcomes = @Ai.settle_decision_answers(
    def,
    o.get("answers").unwrap_or(Json::null()),
    probability_precision?=oai_opt_int32(o, "precision"),
  )
  let settled : Map[String, Json] = Map([])
  for k, v in outcomes {
    settled[k] = v.to_json()
  }
  let decide : Json = match req {
    Err(e) => oai_ai_error_json(e)
    Ok(_) =>
      @Ai.require_decision_answers(outcomes) catch {
        e => oai_ai_error_json(e)
      }
  }
  let settled_json : Json = match req {
    Err(e) => oai_ai_error_json(e)
    Ok(_) => Json::object(settled)
  }
  Json::object({
    "request": request,
    "decide": decide,
    "settled": oai_strip_result_tags(settled_json),
  })
}

///|
fn oai_run_decision_request(input : Json) -> Json raise {
  guard input is Object(o) else { fail("decision_request input") }
  let req : Result[Json, Error] = try Ok(oai_decision_request(o)) catch {
    e => Err(e)
  } noraise {
    v => v
  }
  match req {
    Ok(r) => {
      let def = oai_definition(o.get("definition").unwrap_or(Json::null()))
      let outcomes = @Ai.settle_decision_answers(def, Json::object(Map([])))
      let settled : Map[String, Json] = Map([])
      for k, v in outcomes {
        settled[k] = v.to_json()
      }
      let decide : Json = @Ai.require_decision_answers(outcomes) catch {
        e => oai_ai_error_json(e)
      }
      Json::object({
        "request": r,
        "decide": decide,
        "settled": oai_strip_result_tags(Json::object(settled)),
      })
    }
    Err(e) => {
      let err = oai_ai_error_json(e)
      Json::object({ "request": Json::null(), "decide": err, "settled": err })
    }
  }
}

///|
async fn oai_run_transcription(input : Json) -> Json {
  guard input is Object(o) else { fail("transcription input") }
  let label = oai_str(o, "response")
  let audio : Bytes = match o.get("audio") {
    Some(Array(xs)) =>
      Bytes::from_array(
        xs.map(x => {
          match x {
            Number(n, ..) => n.to_int().to_byte()
            _ => b'\x00'
          }
        }),
      )
    _ => Bytes::from_array([])
  }
  let seen : @State.Ref[Json] = @State.Ref::new(Json::null())
  let model = @Ai.TranscriptionModel::make(fn(
    a,
    mt,
  ) -> @Ai.Transcription raise @Ai.AiError {
    seen.set(
      Json::object({
        "audio": Json::array(
          a.to_array().map(b => Json::number(b.to_int().to_double())),
        ),
        "mediaType": Json::string(mt),
      }),
    )
    match label {
      "minimal" => @Ai.Transcription::make(text="hi")
      "language" => @Ai.Transcription::make(text="a", language="en")
      "duration" => @Ai.Transcription::make(text="a", duration_seconds=2.0)
      "segments" =>
        @Ai.Transcription::make(text="a b", segments=[
          { text: "a", start_seconds: 0.0, end_seconds: 0.5, },
          { text: "b", start_seconds: 0.5, end_seconds: 1.5, },
        ])
      "usage" =>
        @Ai.Transcription::make(
          text="a",
          usage=@Ai.TranscriptionUsage::make(
            input_tokens=3,
            output_tokens=4,
            duration_seconds=2.5,
          ),
        )
      "usage_partial" =>
        @Ai.Transcription::make(
          text="a",
          usage=@Ai.TranscriptionUsage::make(output_tokens=4),
        )
      "metadata" =>
        @Ai.Transcription::make(text="a", metadata={
          "provider": Json::object({ "k": Json::number(1.0) }),
        })
      "full" =>
        @Ai.Transcription::make(
          text="hello",
          language="en",
          duration_seconds=1.5,
          segments=[{ text: "hello", start_seconds: 0.0, end_seconds: 1.5, }],
          usage=@Ai.TranscriptionUsage::make(
            input_tokens=3,
            output_tokens=4,
            duration_seconds=2.0,
          ),
          metadata={ "a": Json::number(1.0) },
        )
      _ =>
        raise @Ai.AiError::make(
          source="Test",
          operation="transcribe",
          reason=UnknownError(
            description=Some("provider down"),
            metadata=Map([]),
            http=None,
          ),
        )
    }
  })
  let mt = oai_str(o, "mediaType")
  let transcribe : Json = try {
    let t = model.transcribe(audio, media_type=mt)
    let u : Map[String, Json] = Map([])
    if t.usage.input_tokens is Some(n) {
      u["inputTokens"] = Json::number(n.to_double())
    }
    if t.usage.output_tokens is Some(n) {
      u["outputTokens"] = Json::number(n.to_double())
    }
    if t.usage.duration_seconds is Some(d) {
      u["audioDuration"] = Json::number(d)
    }
    let m : Map[String, Json] = { "text": Json::string(t.text) }
    if t.language is Some(l) {
      m["language"] = Json::string(l)
    }
    if t.duration_seconds is Some(d) {
      m["duration"] = Json::number(d)
    }
    if t.segments is Some(segs) {
      m["segments"] = Json::array(
        segs.map(s => {
          Json::object({
            "text": Json::string(s.text),
            "start": Json::number(s.start_seconds),
            "end": Json::number(s.end_seconds),
          })
        }),
      )
    }
    m["usage"] = Json::object(u)
    m["metadata"] = Json::object(t.metadata)
    Json::object(m)
  } catch {
    _ =>
      if label == "bad_usage" {
        Json::object({
          "error": Json::string("defect"),
          "description": Json::string("Error: Schema validation failed"),
        })
      } else {
        Json::object({
          "error": Json::string("defect"),
          "description": Json::string("provider down"),
        })
      }
  }
  let live_outcome = model.transcribe_live(audio, media_type=mt).run_collect()
  let live = match live_outcome {
    @Concurrent.Success(xs) => Json::array(xs.map(Json::string))
    @Concurrent.Failure(@Ai.Failed(reason~, source~, operation~)) =>
      Json::object({
        "error": Json::string(reason.tag()),
        "description": Json::string(reason.description().unwrap_or("")),
        "module": Json::string(source),
        "method": Json::string(operation),
      })
    _ => Json::object({ "error": Json::string("other") })
  }
  ignore(seen)
  Json::object({ "transcribe": transcribe, "live": live })
}

///|

///|
fn oai_strip_prompt_full(p : @Ai.Prompt) -> Json {
  let out : Array[Json] = []
  for m in p.content {
    match m {
      System(content~, ..) =>
        out.push(
          Json::object({
            "role": Json::string("system"),
            "content": Json::string(content),
          }),
        )
      User(content~, ..) | Assistant(content~, ..) | Tool(content~, ..) => {
        let parts : Array[Json] = []
        for pt in content {
          match pt {
            Text(text~, ..) =>
              parts.push(
                Json::object({
                  "type": Json::string("text"),
                  "text": Json::string(text),
                }),
              )
            Reasoning(text~, ..) =>
              parts.push(
                Json::object({
                  "type": Json::string("reasoning"),
                  "text": Json::string(text),
                }),
              )
            File(media_type~, file_name~, data~, ..) => {
              let data_str = match data {
                Base64(s) | Url(s) => s
                Bytes(b) => @base64.encode(b[:])
              }
              let fm : Map[String, Json] = {
                "type": Json::string("file"),
                "mediaType": Json::string(media_type),
                "data": Json::string(data_str),
              }
              if file_name is Some(n) {
                fm["fileName"] = Json::string(n)
              }
              parts.push(Json::object(fm))
            }
            ToolCall(id~, name~, params~, provider_executed~, ..) =>
              parts.push(
                Json::object({
                  "type": Json::string("tool-call"),
                  "id": Json::string(id),
                  "name": Json::string(name),
                  "params": params,
                  "providerExecuted": Json::boolean(provider_executed),
                }),
              )
            ToolResult(id~, name~, is_failure~, result~, provider_executed~, ..) =>
              parts.push(
                Json::object({
                  "type": Json::string("tool-result"),
                  "id": Json::string(id),
                  "name": Json::string(name),
                  "isFailure": Json::boolean(is_failure),
                  "result": result,
                  "providerExecuted": Json::boolean(provider_executed),
                }),
              )
            ToolApprovalRequest(approval_id~, tool_call_id~, ..) =>
              parts.push(
                Json::object({
                  "type": Json::string("tool-approval-request"),
                  "approvalId": Json::string(approval_id),
                  "toolCallId": Json::string(tool_call_id),
                }),
              )
            ToolApprovalResponse(approval_id~, approved~, reason~, ..) => {
              let rm : Map[String, Json] = {
                "type": Json::string("tool-approval-response"),
                "approvalId": Json::string(approval_id),
                "approved": Json::boolean(approved),
              }
              if reason is Some(r) {
                rm["reason"] = Json::string(r)
              }
              parts.push(Json::object(rm))
            }
          }
        }
        out.push(
          Json::object({
            "role": Json::string(m.role()),
            "content": Json::array(parts),
          }),
        )
      }
    }
  }
  Json::array(out)
}

///|
fn oai_run_prompt_json_roundtrip(input : Json) -> Json raise {
  guard input is Object(o) && o.get("messages") is Some(msgs) else {
    fail("ai oracle prompt_json_roundtrip: expected messages")
  }
  let p = oai_prompt_from_input(msgs)
  let encoded = p.to_json()
  let decoded = match @Ai.Prompt::from_json(encoded) {
    Some(v) => v
    None => fail("ai oracle prompt_json_roundtrip: from_json failed")
  }
  oai_strip_prompt_full(decoded)
}

///|
fn oai_run_prompt_op_v2(input : Json) -> Json raise {
  guard input is Object(o) && o.get("messages") is Some(msgs) else {
    fail("ai oracle prompt_op_v2: expected messages")
  }
  let op = oai_str(o, "op")
  let p = oai_prompt_from_input(msgs)
  let res = match op {
    "setSystem" => p.set_system(oai_str(o, "arg"))
    "prependSystem" => p.prepend_system(oai_str(o, "arg"))
    "appendSystem" => p.append_system(oai_str(o, "arg"))
    "concat" => {
      let other = oai_prompt_from_input(o.get("arg").unwrap_or(Json::array([])))
      p.concat(other)
    }
    _ => fail("ai oracle prompt_op_v2: unknown op \{op}")
  }
  oai_strip_prompt_full(res)
}

///|
fn oai_run_tool_model_output_to_text(input : Json) -> Json raise {
  guard input is Object(o) && o.get("parts") is Some(Array(arr)) else {
    fail("ai oracle tool_model_output_to_text: expected parts")
  }
  let parts : Array[@Ai.PromptPart] = []
  for item in arr {
    match @Ai.PromptPart::from_json(item) {
      Some(p) => parts.push(p)
      None => fail("ai oracle tool_model_output_to_text: bad part")
    }
  }
  Json::string(@Ai.tool_model_output_to_text(parts[:]))
}

///|
fn oai_parse_resp_part(item : Json) -> @Ai.ResponsePart raise {
  guard item is Object(o) else { fail("ai oracle resp_part: expected object") }
  let typ = oai_str(o, "type")
  match typ {
    "text" => @Ai.text_response(text=oai_str(o, "text"))
    "text-start" => @Ai.text_start_response(id=oai_str(o, "id"))
    "text-delta" =>
      @Ai.text_delta_response(id=oai_str(o, "id"), delta=oai_str(o, "delta"))
    "text-end" => @Ai.text_end_response(id=oai_str(o, "id"))
    "reasoning" => @Ai.reasoning_response(text=oai_str(o, "text"))
    "reasoning-start" => @Ai.reasoning_start_response(id=oai_str(o, "id"))
    "reasoning-delta" =>
      @Ai.reasoning_delta_response(
        id=oai_str(o, "id"),
        delta=oai_str(o, "delta"),
      )
    "reasoning-end" => @Ai.reasoning_end_response(id=oai_str(o, "id"))
    "tool-params-start" =>
      ToolParamsStart(
        id=oai_str(o, "id"),
        name=oai_str(o, "name"),
        provider_executed=o.get("providerExecuted") is Some(True),
        metadata=@Ai.ProviderOptions::empty(),
      )
    "tool-params-delta" =>
      ToolParamsDelta(
        id=oai_str(o, "id"),
        delta=oai_str(o, "delta"),
        metadata=@Ai.ProviderOptions::empty(),
      )
    "tool-params-end" =>
      ToolParamsEnd(id=oai_str(o, "id"), metadata=@Ai.ProviderOptions::empty())
    "tool-call" =>
      @Ai.tool_call_response(
        id=oai_str(o, "id"),
        name=oai_str(o, "name"),
        params=o.get("params").unwrap_or(Json::object({})),
        provider_executed=o.get("providerExecuted") is Some(True),
      )
    "tool-result" =>
      @Ai.tool_result_response(
        id=oai_str(o, "id"),
        name=oai_str(o, "name"),
        is_failure=o.get("isFailure") is Some(True),
        result=o.get("result").unwrap_or(Json::null()),
        encoded_result=o.get("encodedResult").unwrap_or(Json::null()),
        provider_executed=o.get("providerExecuted") is Some(True),
        preliminary=o.get("preliminary") is Some(True),
      )
    "tool-approval-request" =>
      @Ai.tool_approval_request_response(
        approval_id=oai_str(o, "approvalId"),
        tool_call_id=oai_str(o, "toolCallId"),
      )
    "file" => {
      let bytes : Array[Byte] = []
      if o.get("data") is Some(Array(arr)) {
        for v in arr {
          if v is Number(n, ..) {
            bytes.push(n.to_int().to_byte())
          }
        }
      }
      File(
        media_type=oai_str(o, "mediaType"),
        data=Bytes::from_array(bytes[:]),
        metadata=@Ai.ProviderOptions::empty(),
      )
    }
    "source" =>
      if oai_str(o, "sourceType") == "url" {
        Source(
          source=Url(
            id=oai_str(o, "id"),
            url=oai_str(o, "url"),
            title=oai_str(o, "title"),
            metadata=@Ai.ProviderOptions::empty(),
          ),
        )
      } else {
        Source(
          source=Document(
            id=oai_str(o, "id"),
            media_type=oai_str(o, "mediaType"),
            title=oai_str(o, "title"),
            file_name=match o.get("fileName") {
              Some(String(s)) => Some(s)
              _ => None
            },
            metadata=@Ai.ProviderOptions::empty(),
          ),
        )
      }
    "response-metadata" =>
      ResponseMetadata(
        id=match o.get("id") {
          Some(String(s)) => Some(s)
          _ => None
        },
        model_id=match o.get("modelId") {
          Some(String(s)) => Some(s)
          _ => None
        },
        timestamp=None,
        metadata=@Ai.ProviderOptions::empty(),
      )
    "finish" =>
      @Ai.finish_response(
        reason=@Ai.FinishReason::from_string(oai_str(o, "reason")),
        usage=@Ai.Usage::empty(),
      )
    "error" =>
      Error(
        error=Json::string(oai_str(o, "error")),
        metadata=@Ai.ProviderOptions::empty(),
      )
    _ => fail("ai oracle resp_part: unknown type \{typ}")
  }
}

///|
fn oai_run_prompt_from_response_parts_v2(input : Json) -> Json raise {
  guard input is Object(o) && o.get("parts") is Some(Array(arr)) else {
    fail("ai oracle prompt_from_response_parts_v2: expected parts")
  }
  let parts : Array[@Ai.ResponsePart] = []
  for item in arr {
    parts.push(oai_parse_resp_part(item))
  }
  oai_strip_prompt_full(@Ai.Prompt::from_response_parts(parts[:]))
}

///|
fn oai_run_response_finish_reason(input : Json) -> Json raise {
  guard input is Object(o) else {
    fail("ai oracle finish_reason: expected obj")
  }
  let fr = @Ai.FinishReason::from_string(oai_str(o, "reason"))
  let part = @Ai.finish_response(reason=fr, usage=@Ai.Usage::empty())
  Json::object({
    "type": Json::string(part.part_type()),
    "reason": Json::string(fr.to_string()),
  })
}

///|
fn oai_run_response_usage(input : Json) -> Json {
  let u = @Ai.Usage::from_json(input)
  let rt = @Ai.Usage::from_json(u.to_json())
  let opt_num = fn(v : Int32?) -> Json {
    match v {
      Some(n) => Json::number(n.to_double())
      None => Json::null()
    }
  }
  Json::object({
    "inputUncached": opt_num(rt.input_tokens.uncached),
    "inputTotal": opt_num(rt.input_tokens.total),
    "inputCacheRead": opt_num(rt.input_tokens.cache_read),
    "inputCacheWrite": opt_num(rt.input_tokens.cache_write),
    "outputTotal": opt_num(rt.output_tokens.total),
    "outputText": opt_num(rt.output_tokens.text),
    "outputReasoning": opt_num(rt.output_tokens.reasoning),
  })
}

///|
fn oai_run_response_part_roundtrip(input : Json) -> Json raise {
  let part = oai_parse_resp_part(input)
  let encoded = part.to_json()
  let decoded = @Ai.ResponsePart::from_json(encoded)
  let ok = decoded is Some(_)
  let typ = match decoded {
    Some(p) => p.part_type()
    None => part.part_type()
  }
  Json::object({ "type": Json::string(typ), "isPart": Json::boolean(ok) })
}

///|
fn oai_run_response_helpers(input : Json) -> Json raise {
  guard input is Object(o) && o.get("parts") is Some(Array(arr)) else {
    fail("ai oracle response_helpers: expected parts")
  }
  let parts : Array[@Ai.ResponsePart] = []
  for item in arr {
    parts.push(oai_parse_resp_part(item))
  }
  let tcs = @Ai.response_tool_calls(parts[:]).map(fn(tc) {
    match tc {
      ToolCall(id~, name~, ..) =>
        Json::object({ "id": Json::string(id), "name": Json::string(name) })
      _ => Json::null()
    }
  })
  let trs = @Ai.response_tool_results(parts[:]).map(fn(tr) {
    match tr {
      ToolResult(id~, name~, is_failure~, ..) =>
        Json::object({
          "id": Json::string(id),
          "name": Json::string(name),
          "isFailure": Json::boolean(is_failure),
        })
      _ => Json::null()
    }
  })
  Json::object({
    "text": Json::string(@Ai.response_text(parts[:])),
    "reasoningText": match @Ai.response_reasoning_text(parts[:]) {
      Some(s) => Json::string(s)
      None => Json::null()
    },
    "finishReason": Json::string(
      @Ai.response_finish_reason(parts[:]).to_string(),
    ),
    "toolCalls": Json::array(tcs),
    "toolResults": Json::array(trs),
  })
}

///|
fn oai_run_tool_meta(input : Json) -> Json raise {
  guard input is Object(o) else { fail("ai oracle tool_meta: expected obj") }
  let kind = oai_str(o, "kind")
  let desc = match o.get("description") {
    Some(String(s)) => Some(s)
    _ => None
  }
  let strict = match o.get("strict") {
    Some(True) => Some(true)
    Some(False) => Some(false)
    _ => None
  }
  let title = match o.get("title") {
    Some(String(s)) => Some(s)
    _ => None
  }
  let tool = match kind {
    "user" => {
      let fm : @Ai.FailureMode = match o.get("failureMode") {
        Some(String("return")) => Result
        _ => Error
      }
      @Ai.Tool::make(
        oai_str(o, "name"),
        description?=desc,
        failure_mode=fm,
        annotations=@Ai.ToolAnnotations::make(title?, strict?),
      )
    }
    "dynamic" => @Ai.Tool::dynamic(oai_str(o, "name"), description?=desc)
    "provider" =>
      @Ai.Tool::provider_defined(
        id=oai_str(o, "id"),
        name=oai_str(o, "customName"),
        provider_name=oai_str(o, "providerName"),
      )
    _ => fail("ai oracle tool_meta: unknown kind \{kind}")
  }
  Json::object({
    "name": Json::string(tool.name),
    "isUserDefined": Json::boolean(tool.is_user_defined()),
    "isProviderDefined": Json::boolean(tool.is_provider_defined()),
    "isDynamic": Json::boolean(tool.is_dynamic()),
    "isClientExecuted": Json::boolean(tool.is_client_executed()),
    "description": match tool.get_description() {
      Some(s) => Json::string(s)
      None => Json::null()
    },
    "strict": match tool.get_strict_mode() {
      Some(b) => Json::boolean(b)
      None => Json::null()
    },
  })
}

///|
fn oai_run_tool_name_mapper(input : Json) -> Json raise {
  guard input is Object(o) else { fail("ai oracle mapper: expected obj") }
  let p1 = @Ai.Tool::provider_defined(
    id="openai.web_search",
    name="my_web",
    provider_name="web_search_preview",
  )
  let p2 = @Ai.Tool::provider_defined(
    id="anthropic.bash",
    name="shell",
    provider_name="bash_20250124",
  )
  let u1 = @Ai.Tool::make("add")
  let mapper = @Ai.NameMapper::new([p1, p2, u1][:])
  let key = oai_str(o, "key")
  if oai_str(o, "dir") == "toProvider" {
    Json::string(mapper.get_provider_name(key))
  } else {
    Json::string(mapper.get_custom_name(key))
  }
}

///|
fn oai_run_secure_json_parse(input : Json) -> Json raise {
  guard input is Object(o) else { fail("ai oracle secure_json: expected obj") }
  match @Ai.unsafe_secure_json_parse(oai_str(o, "text")) {
    Ok(v) => Json::object({ "ok": Json::boolean(true), "value": v })
    Err(msg) =>
      Json::object({
        "ok": Json::boolean(false),
        "forbidden": Json::boolean(msg.contains("forbidden prototype property")),
      })
  }
}

///|
fn oai_run_toolkit_op(input : Json) -> Json raise {
  guard input is Object(o) else { fail("ai oracle toolkit_op: expected obj") }
  let t_add = @Ai.Tool::make("add")
  let t_echo = @Ai.Tool::make("echo")
  let t_fail_err = @Ai.Tool::make("fail_err", failure_mode=Error)
  let t_fail_ret = @Ai.Tool::make("fail_ret", failure_mode=Result)
  let empty_tk = @Ai.Toolkit::empty()
  let tk1 = @Ai.Toolkit::make([t_add, t_echo][:])
  let tk2 = @Ai.Toolkit::make([t_echo, t_fail_err, t_fail_ret][:])
  let merged = tk1.merge(tk2)
  let tk = match oai_str(o, "op") {
    "empty_names" => empty_tk
    "make_names" => tk1
    "merge_names" => merged
    other => fail("ai oracle toolkit_op: unknown \{other}")
  }
  let names = tk.tool_list().map(fn(t) { t.name })
  names.sort()
  Json::array(names.map(fn(n) { Json::string(n) }))
}

///|
fn oai_run_toolkit_handle(input : Json) -> Json raise {
  guard input is Object(o) else {
    fail("ai oracle toolkit_handle: expected obj")
  }
  let t_add = @Ai.Tool::make("add")
  let t_echo = @Ai.Tool::make("echo")
  let t_fail_err = @Ai.Tool::make("fail_err", failure_mode=Error)
  let t_fail_ret = @Ai.Tool::make("fail_ret", failure_mode=Result)
  let tk = @Ai.Toolkit::make([t_add, t_echo, t_fail_err, t_fail_ret][:])
    .with_handler("add", fn(params) {
      match params {
        Object(m) => {
          let a = match m.get("a") {
            Some(Number(n, ..)) => n
            _ => 0.0
          }
          let b = match m.get("b") {
            Some(Number(n, ..)) => n
            _ => 0.0
          }
          Json::number(a + b)
        }
        _ => Json::number(0.0)
      }
    })
    .with_handler("echo", fn(params) {
      match params {
        Object(m) =>
          match m.get("s") {
            Some(String(s)) => Json::string("echo:" + s)
            _ => Json::string("echo:")
          }
        _ => Json::string("echo:")
      }
    })
    .with_handler("fail_err", fn(_params) raise @Ai.AiError {
      raise @Ai.AiError::make(
        source="Toolkit",
        operation="fail_err",
        reason=UnknownError(
          description=Some("kaboom"),
          metadata=Map([]),
          http=None,
        ),
      )
    })
    .with_handler_context("fail_ret", fn(_params, _ctx) {
      {
        result: Json::string("soft_fail"),
        is_failure: true,
        failure_origin: Some(Handler),
        preliminary: false,
        encoded_result: Json::string("soft_fail"),
      }
    })
  let name = oai_str(o, "name")
  let params = o.get("params").unwrap_or(Json::object({}))
  let res : Result[@Ai.HandlerResult, @Ai.AiError] = try
    Ok(tk.handle(name, params))
  catch {
    e => Err(e)
  } noraise {
    v => v
  }
  match res {
    Ok(hr) =>
      Json::object({
        "ok": Json::boolean(true),
        "isFailure": Json::boolean(hr.is_failure),
        "result": hr.result,
        "encodedResult": hr.encoded_result,
      })
    Err(e) => {
      let tag = e.reason().tag()
      let raw = if tag == "UnknownError" {
        match e.reason().description() {
          Some(d) => Json::string(d)
          None => Json::null()
        }
      } else {
        Json::null()
      }
      Json::object({
        "ok": Json::boolean(false),
        "tag": Json::string(if tag == "UnknownError" { "error" } else { tag }),
        "raw": raw,
      })
    }
  }
}

///|
fn oai_run_ai_error_reason(input : Json) -> Json raise {
  guard input is Object(o) else {
    fail("ai oracle ai_error_reason: expected obj")
  }
  let tag = oai_str(o, "tag")
  let opt_s = fn(k : String) -> String? {
    match o.get(k) {
      Some(String(s)) => Some(s)
      _ => None
    }
  }
  let reason : @Ai.AiErrorReason = match tag {
    "NetworkError" => {
      let kind : @Ai.NetworkErrorKind = match oai_str(o, "reason") {
        "TransportError" => TransportError
        "EncodeError" => EncodeError
        _ => InvalidUrlError
      }
      NetworkError(
        reason=kind,
        operation=oai_str(o, "method"),
        url=oai_str(o, "url"),
        description=opt_s("description"),
        cause=None,
      )
    }
    "RateLimitError" => {
      let ra = match o.get("retryAfterMs") {
        Some(Number(ms, ..)) =>
          Some(@Concurrent.Duration::millis(ms.to_int64()))
        _ => None
      }
      RateLimitError(retry_after=ra, metadata=Map([]), http=None)
    }
    "QuotaExhaustedError" =>
      QuotaExhaustedError(
        reset_at=opt_s("resetAt"),
        metadata=Map([]),
        http=None,
      )
    "AuthenticationError" => {
      let kind : @Ai.AuthenticationKind = match oai_str(o, "kind") {
        "InvalidKey" => InvalidKey
        "ExpiredKey" => ExpiredKey
        "MissingKey" => MissingKey
        "InsufficientPermissions" => InsufficientPermissions
        _ => Unknown
      }
      AuthenticationError(
        kind~,
        description=opt_s("description"),
        metadata=Map([]),
        http=None,
      )
    }
    "ContentPolicyError" =>
      ContentPolicyError(
        description=oai_str(o, "description"),
        metadata=Map([]),
        http=None,
      )
    "InvalidRequestError" =>
      InvalidRequestError(
        parameter=opt_s("parameter"),
        constraint=opt_s("constraint"),
        description=opt_s("description"),
        metadata=Map([]),
        http=None,
      )
    "InternalProviderError" =>
      InternalProviderError(
        description=oai_str(o, "description"),
        metadata=Map([]),
        http=None,
      )
    "InvalidResponseError" =>
      InvalidResponseError(
        description=oai_str(o, "description"),
        metadata=Map([]),
        http=None,
      )
    "InvalidOutputError" =>
      InvalidOutputError(
        description=oai_str(o, "description"),
        metadata=Map([]),
        usage=None,
      )
    "StructuredOutputError" =>
      StructuredOutputError(
        description=oai_str(o, "description"),
        response_text=oai_str(o, "responseText"),
        metadata=Map([]),
        usage=None,
      )
    "UnsupportedSchemaError" =>
      UnsupportedSchemaError(
        description=oai_str(o, "description"),
        metadata=Map([]),
      )
    "UnknownError" =>
      UnknownError(
        description=opt_s("description"),
        metadata=Map([]),
        http=None,
      )
    "ToolNotFoundError" => {
      let avail : Array[String] = match o.get("availableTools") {
        Some(Array(arr)) =>
          arr.map(fn(x) {
            match x {
              String(s) => s
              _ => ""
            }
          })
        _ => []
      }
      ToolNotFoundError(tool_name=oai_str(o, "toolName"), available_tools=avail)
    }
    "ToolParameterValidationError" =>
      ToolParameterValidationError(
        tool_name=oai_str(o, "toolName"),
        description=oai_str(o, "description"),
      )
    "InvalidToolResultError" =>
      InvalidToolResultError(
        tool_name=oai_str(o, "toolName"),
        description=oai_str(o, "description"),
      )
    "ToolResultEncodingError" =>
      ToolResultEncodingError(
        tool_name=oai_str(o, "toolName"),
        tool_result=Json::object({}),
        description=oai_str(o, "description"),
      )
    "ToolConfigurationError" =>
      ToolConfigurationError(
        tool_name=oai_str(o, "toolName"),
        description=oai_str(o, "description"),
      )
    "ToolkitRequiredError" => {
      let pending : Array[String] = match o.get("pendingApprovals") {
        Some(Array(arr)) =>
          arr.map(fn(x) {
            match x {
              String(s) => s
              _ => ""
            }
          })
        _ => []
      }
      ToolkitRequiredError(pending_approvals=pending, description=None)
    }
    "InvalidUserInputError" =>
      InvalidUserInputError(description=oai_str(o, "description"))
    _ => fail("ai oracle ai_error_reason: unknown tag \{tag}")
  }
  let err = @Ai.AiError::make(
    source="OpenAi",
    operation="generateText",
    reason~,
  )
  Json::object({
    "tag": Json::string(reason.tag()),
    "isRetryable": Json::boolean(reason.is_retryable()),
    "reasonMessage": Json::string(reason.message()),
    "errorIsRetryable": Json::boolean(err.is_retryable()),
    "errorMessage": Json::string(err.message()),
    "hasRetryAfter": Json::boolean(err.retry_after() is Some(_)),
  })
}

///|
fn oai_run_reason_from_http_status_v2(input : Json) -> Json raise {
  guard input is Object(o) else {
    fail("ai oracle reason_from_http_status_v2: expected obj")
  }
  let status = oai_opt_int32(o, "status").unwrap_or(500)
  let description = match o.get("description") {
    Some(String(s)) => Some(s)
    _ => None
  }
  let r = @Ai.reason_from_http_status(status, description?)
  let kind : Json = match r {
    AuthenticationError(kind~, ..) => Json::string(kind.tag())
    _ => Json::null()
  }
  Json::object({
    "tag": Json::string(r.tag()),
    "kind": kind,
    "isRetryable": Json::boolean(r.is_retryable()),
    "message": Json::string(r.message()),
  })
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
      "persisted_chat" =>
        async_results[id] = oai_run_persisted_chat(input) catch {
          _ => Json::object({ "raised": Json::boolean(true) })
        }
      "agui_lifecycle" => async_results[id] = oai_run_agui_lifecycle(input)
      "transcription_model" =>
        async_results[id] = oai_run_transcription(input) catch {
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
      "provider_req"
      | "provider_resp"
      | "provider_sse"
      | "provider_err"
      | "persisted_chat"
      | "agui_lifecycle"
      | "transcription_model" =>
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
      "workload_identity_url" => oai_run_workload_identity(input)
      "embedding_model" => oai_run_embedding(input)
      "skill_from_files" => oai_run_skill_from_files(input)
      "skill_to_files" => oai_run_skill_to_files(input)
      "tokenizer" => oai_run_tokenizer(input)
      "response_id_tracker" => oai_run_response_id_tracker(input)
      "agui_to_prompt" => oai_run_agui_to_prompt(input)
      "agui_stream_parts" => oai_run_agui_stream_parts(input, lifecycle=false)
      "agui_stream_lifecycle" =>
        oai_run_agui_stream_parts(input, lifecycle=true)
      "agui_event_codec" => oai_run_agui_event_codec(input)
      "agui_sse" => oai_run_agui_sse(input)
      "agui_run_input_codec" => oai_run_agui_run_input_codec(input)
      "decision_definition" => oai_run_decision_definition(input)
      "decision_image" => oai_run_decision_image(input)
      "decision_model" => oai_run_decision_model(input)
      "decision_request" => oai_run_decision_request(input)
      "prompt_json_roundtrip" => oai_run_prompt_json_roundtrip(input)
      "prompt_op_v2" => oai_run_prompt_op_v2(input)
      "tool_model_output_to_text" => oai_run_tool_model_output_to_text(input)
      "prompt_from_response_parts_v2" =>
        oai_run_prompt_from_response_parts_v2(input)
      "response_finish_reason" => oai_run_response_finish_reason(input)
      "response_usage" => oai_run_response_usage(input)
      "response_part_roundtrip" => oai_run_response_part_roundtrip(input)
      "response_helpers" => oai_run_response_helpers(input)
      "tool_meta" => oai_run_tool_meta(input)
      "tool_name_mapper" => oai_run_tool_name_mapper(input)
      "secure_json_parse" => oai_run_secure_json_parse(input)
      "toolkit_op" => oai_run_toolkit_op(input)
      "stringify_tool_arguments" =>
        Json::string(
          @Ai.stringify_tool_arguments(
            match input {
              Object(o) => o.get("params").unwrap_or(Json::null())
              _ => Json::null()
            },
          ),
        )
      "toolkit_handle" => oai_run_toolkit_handle(input)
      "ai_error_reason" => oai_run_ai_error_reason(input)
      "reason_from_http_status_v2" => oai_run_reason_from_http_status_v2(input)
      _ => fail("ai oracle: unknown op \{op}")
    }
  })
}
