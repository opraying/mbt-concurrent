///|
test "Prompt make, concat, and system helpers" {
  let user = @Ai.Prompt::make("hello")
  assert_eq(user.plain_text(), "hello")
  assert_eq(user.content.length(), 1)
  let with_sys = user.set_system("you are helpful")
  assert_eq(with_sys.system_text(), Some("you are helpful"))
  let prepended = with_sys.prepend_system("be brief")
  // Effect prepend_system inserts a new system message and keeps the original
  // messages, so both system texts remain.
  assert_eq(prepended.content.length(), with_sys.content.length() + 1)
  match prepended.content[0] {
    @Ai.System(content~, ..) => assert_eq(content, "be briefyou are helpful")
    _ => fail("expected a leading system message")
  }
  let a = @Ai.Prompt::make("a")
  let b = @Ai.Prompt::make("b")
  let both = a.concat(b)
  assert_eq(both.plain_text(), "ab")
  assert_eq(@Ai.Prompt::empty().content.length(), 0)
  let from_msgs = @Ai.Prompt::from_messages([
    @Ai.system_message(content="sys"),
    @Ai.user_message_text("q"),
  ])
  assert_eq(from_msgs.system_text(), Some("sys"))
}

///|
test "Response text helpers and @Ai.Prompt::from_response_parts" {
  let parts = [
    @Ai.text_response(text="Hello"),
    @Ai.text_response(text=" world"),
    @Ai.finish_response(),
  ]
  assert_eq(@Ai.response_text(parts[:]), "Hello world")
  let prompt = @Ai.Prompt::from_response_parts(parts[:])
  assert_eq(prompt.plain_text(), "Hello world")
  let calls = [
    @Ai.tool_call_response(
      id="c1",
      name="echo",
      params=Json::object({ "x": Json::string("y") }),
    ),
    @Ai.tool_result_response(
      id="c1",
      name="echo",
      is_failure=false,
      result=Json::object({ "ok": Json::boolean(true) }),
    ),
  ]
  assert_eq(@Ai.response_tool_calls(calls[:]).length(), 1)
  assert_eq(@Ai.response_tool_results(calls[:]).length(), 1)
}

///|
test "scripted LanguageModel returns prepared turns and then fails" {
  let model = @Ai.LanguageModel::scripted([
    [@Ai.text_response(text="one")],
    [@Ai.text_response(text="two")],
  ])
  let first = model.generate_text_from("a")
  assert_eq(first.text(), "one")
  let second = model.generate_text_from("b")
  assert_eq(second.text(), "two")
  let exhausted = model.generate_text_from("c") catch {
    err => {
      ignore(err)
      return
    }
  }
  ignore(exhausted)
  fail("expected InvalidResponseError after scripted turns are exhausted")
}

///|
test "LanguageModel tool loop resolves a server tool through the toolkit" {
  let echo = @Ai.Tool::make("echo", description="echo the input")
  let toolkit = @Ai.Toolkit::make([echo]).with_handler("echo", fn(params) {
    params
  })
  let params = Json::object({ "text": Json::string("hi") })
  let model = @Ai.LanguageModel::scripted([
    [
      @Ai.tool_call_response(id="call-1", name="echo", params~),
      @Ai.finish_response(),
    ],
  ])
  let response = model.generate_text(
    @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("use echo"), toolkit=toolkit),
  )
  let results = @Ai.response_tool_results(response.content[:])
  assert_eq(results.length(), 1)
  match results[0] {
    @Ai.ToolResult(id~, name~, is_failure~, result~, preliminary~, ..) => {
      assert_eq(id, "call-1")
      assert_eq(name, "echo")
      assert_eq(is_failure, false)
      assert_eq(result, params)
      assert_eq(preliminary, false)
    }
    _ => fail("expected a tool-result part")
  }
}

///|
test "client-executed tools are not handled by the toolkit" {
  let client = @Ai.Tool::make("pick", description="client side", execution=@Ai.Client)
  let toolkit = @Ai.Toolkit::make([client])
  let model = @Ai.LanguageModel::scripted([
    [@Ai.tool_call_response(id="c", name="pick", params=Json::object(Map([])))],
  ])
  let response = model.generate_text(
    @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("pick"), toolkit=toolkit),
  )
  assert_eq(@Ai.response_tool_results(response.content[:]).length(), 0)
  assert_eq(@Ai.response_tool_calls(response.content[:]).length(), 1)
}

///|
test "Chat appends the prompt and model reply to history" {
  let chat = @Ai.Chat::empty()
  let model = @Ai.LanguageModel::scripted([[@Ai.text_response(text="pong")]])
  let response = chat.generate_text_from(model, "ping")
  assert_eq(response.text(), "pong")
  let history = chat.history()
  assert_eq(history.content.length(), 2)
  match history.content[0] {
    @Ai.User(..) => ()
    _ => fail("expected a user message first")
  }
  match history.content[1] {
    @Ai.Assistant(..) => assert_eq(history.plain_text().contains("pong"), true)
    _ => fail("expected an assistant message second")
  }
  let exported = chat.export_history()
  let restored = @Ai.Chat::from_export(exported)
  assert_eq(restored.history().plain_text(), history.plain_text())
}

///|
test "AgUi.@Ai.to_prompt drops untrusted instructions and keeps user text" {
  let input = @Ai.RunAgentInput::make(
    thread_id="t",
    run_id="r",
    messages=[
      @Ai.System(id="s", content="secret", metadata=None),
      @Ai.User(id="u", content=@Ai.Text("hello"), metadata=None),
      @Ai.Assistant(
        id="a",
        content=Some("hi"),
        tool_calls=[],
        metadata=None,
      ),
    ],
    context=[{ description: "env", value: "prod" }],
  )
  let dropped = @Ai.to_prompt(input)
  assert_eq(dropped.system_text(), None)
  assert_eq(dropped.content.length(), 2)
  let trusted = @Ai.to_prompt(input, trust_client_instructions=true)
  assert_eq(trusted.content.length(), 4) // context system + system + user + assistant
  match trusted.content[0] {
    @Ai.System(content~, ..) => assert_eq(content, "env:\nprod")
    _ => fail("expected context to become a leading system message")
  }
}

///|
test "AgUi.@Ai.to_prompt names tool results after the latest preceding call id" {
  let input = @Ai.RunAgentInput::make(
    thread_id="t",
    run_id="r",
    messages=[
      @Ai.Assistant(
        id="a",
        content=None,
        tool_calls=[{ id: "c1", name: "echo", arguments: "{\"n\":1}" }],
        metadata=None,
      ),
      @Ai.Tool(
        id="m",
        tool_call_id="c1",
        content=@Ai.Text("{\"ok\":true}"),
        error=None,
        metadata=None,
      ),
    ],
  )
  let prompt = @Ai.to_prompt(input)
  assert_eq(prompt.content.length(), 2)
  match prompt.content[1] {
    @Ai.Tool(content~, ..) =>
      match content[0] {
        @Ai.ToolResult(id~, name~, is_failure~, ..) => {
          assert_eq(id, "c1")
          assert_eq(name, "echo")
          assert_eq(is_failure, false)
        }
        _ => fail("expected a tool-result part")
      }
    _ => fail("expected a tool message")
  }
}

///|
test "AgUi @Ai.events_from_parts and @Ai.with_run_lifecycle_parts" {
  let parts = [
    @Ai.text_start_response(id="m1"),
    @Ai.text_delta_response(id="m1", delta="Hello"),
    @Ai.text_end_response(id="m1"),
    @Ai.finish_response(),
  ]
  let events = @Ai.events_from_parts(parts[:])
  assert_eq(events.length() > 0, true)
  assert_eq(events[0].event_type(), "STEP_STARTED")
  assert_eq(events[1].event_type(), "TEXT_MESSAGE_START")
  let wrapped = @Ai.with_run_lifecycle_parts(events[:], thread_id="thread", run_id="run")
  assert_eq(wrapped[0].event_type(), "RUN_STARTED")
  match wrapped[0] {
    @Ai.RunStarted(protocol_version~, thread_id~, run_id~) => {
      assert_eq(protocol_version, Some("1.0"))
      assert_eq(thread_id, "thread")
      assert_eq(run_id, "run")
    }
    _ => fail("expected RUN_STARTED")
  }
  assert_eq(wrapped[wrapped.length() - 1].event_type(), "RUN_FINISHED")
}

///|
test "@Ai.with_run_lifecycle_parts closes an open text message" {
  let events = [
    @Ai.TextMessageStart(message_id="m", role="assistant", subagent_run_id=None),
    @Ai.TextMessageContent(message_id="m", delta="hi", subagent_run_id=None),
  ]
  let wrapped = @Ai.with_run_lifecycle_parts(events[:], thread_id="t", run_id="r")
  let types : Array[String] = []
  for ev in wrapped {
    types.push(ev.event_type())
  }
  assert_eq(types[0], "RUN_STARTED")
  assert_eq(types[types.length() - 2], "TEXT_MESSAGE_END")
  assert_eq(types[types.length() - 1], "RUN_FINISHED")
}

///|
test "AgUiSchema @Ai.protocol_version and event JSON round-trip" {
  assert_eq(@Ai.protocol_version, "1.0")
  let ev = @Ai.TextMessageStart(message_id="m", role="assistant", subagent_run_id=None)
  let decoded = @Ai.AgUiEvent::from_json(ev.to_json()).unwrap()
  assert_eq(decoded, ev)
  let input = @Ai.RunAgentInput::make(
    thread_id="t",
    run_id="r",
    messages=[@Ai.User(id="u", content=@Ai.Text("hi"), metadata=None)],
  )
  let again = @Ai.RunAgentInput::from_json(input.to_json()).unwrap()
  assert_eq(again.thread_id, "t")
  assert_eq(again.messages.length(), 1)
  let ep = @Ai.endpoint("agent", "/agent")
  assert_eq(ep.http_method, "POST")
  assert_eq(@Ai.layer_http("/agent").cache_control, "no-cache")
}
