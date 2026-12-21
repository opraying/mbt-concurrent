/// Wave 13 follow-up: Chat persistence, maxSteps auto-loop, incremental
/// stream_text, and AgUiServer HttpApi/SSE mounting.

///|
fn[T, E : Show] expect_success(outcome : @Concurrent.Outcome[T, E]) -> T raise {
  match outcome {
    Success(value) => value
    Failure(err) | FailureWithCleanup(err, _) =>
      fail("expected success, got failure: \{err}")
    Interrupted(r) | InterruptedWithCleanup(r, _) =>
      fail("expected success, got interrupted: \{r}")
    Defect(d) => fail("expected success, got defect: \{d}")
  }
}

///|
fn scripted_echo(text : String) -> @Ai.LanguageModel {
  @Ai.LanguageModel::scripted([
    [@Ai.text_response(text~), @Ai.finish_response()],
  ])
}

///|
fn server_echo_tool() -> @Ai.Toolkit {
  let echo = @Ai.Tool::make("echo", description="echo the input")
  @Ai.Toolkit::make([echo]).with_handler("echo", fn(params) {
    match params {
      Object(m) =>
        match m.get("msg") {
          Some(String(s)) => Json::string(s)
          _ => Json::string("")
        }
      _ => Json::string("")
    }
  })
}

///|
async test "@Ai.Chat.stream_text loops resolved tool rounds up to max_steps" {
  let toolkit = server_echo_tool()
  let model = @Ai.LanguageModel::scripted([
    [
      @Ai.tool_call_response(
        id="c1",
        name="echo",
        params=Json::object({ "msg": Json::string("one") }),
      ),
      @Ai.finish_response(reason=@Ai.ToolCalls),
    ],
    [
      @Ai.tool_call_response(
        id="c2",
        name="echo",
        params=Json::object({ "msg": Json::string("two") }),
      ),
      @Ai.finish_response(reason=@Ai.ToolCalls),
    ],
    [@Ai.text_response(text="done"), @Ai.finish_response()],
  ])
  let chat = @Ai.Chat::empty()
  let parts = expect_success(
    chat
    .stream_text(
      model,
      @Ai.GenerateOptions::make(
        prompt=@Ai.Prompt::make("go"),
        toolkit~,
        max_steps=3,
      ),
    )
    .run_collect(),
  )
  let types : Array[String] = []
  for part in parts {
    types.push(part.part_type())
  }
  assert_eq(types.contains("tool-call"), true)
  assert_eq(types.contains("tool-result"), true)
  assert_eq(types.contains("text"), true)
  // Two resolved tool rounds plus a final text turn: 3 finish parts.
  let mut finishes = 0
  for part in parts {
    if part is @Ai.Finish(..) {
      finishes = finishes + 1
    }
  }
  assert_eq(finishes, 3)
  assert_eq(chat.history().plain_text().contains("done"), true)
}

///|
async test "@Ai.Chat.stream_text stops after max_steps even if tools remain" {
  let toolkit = server_echo_tool()
  let model = @Ai.LanguageModel::scripted([
    [
      @Ai.tool_call_response(
        id="c1",
        name="echo",
        params=Json::object({ "msg": Json::string("one") }),
      ),
      @Ai.finish_response(reason=@Ai.ToolCalls),
    ],
    [
      @Ai.tool_call_response(
        id="c2",
        name="echo",
        params=Json::object({ "msg": Json::string("two") }),
      ),
      @Ai.finish_response(reason=@Ai.ToolCalls),
    ],
    [@Ai.text_response(text="done"), @Ai.finish_response()],
  ])
  let chat = @Ai.Chat::empty()
  let parts = expect_success(
    chat
    .stream_text(
      model,
      @Ai.GenerateOptions::make(
        prompt=@Ai.Prompt::make("go"),
        toolkit~,
        max_steps=1,
      ),
    )
    .run_collect(),
  )
  let mut finishes = 0
  let mut texts = 0
  for part in parts {
    if part is @Ai.Finish(..) {
      finishes = finishes + 1
    }
    if part is @Ai.Text(..) {
      texts = texts + 1
    }
  }
  assert_eq(finishes, 1)
  assert_eq(texts, 0)
  assert_eq(chat.history().plain_text().contains("done"), false)
}

///|
test "@Ai.should_continue_round is false for client-executed tool calls" {
  let parts = [
    @Ai.tool_call_response(id="c1", name="frontend", params=Json::object({})),
    @Ai.finish_response(reason=@Ai.ToolCalls),
  ]
  assert_false(@Ai.should_continue_round(parts[:]))
  let resolved = [
    @Ai.tool_call_response(id="c1", name="echo", params=Json::object({})),
    @Ai.tool_result_response(
      id="c1",
      name="echo",
      is_failure=false,
      result=Json::string("ok"),
    ),
    @Ai.finish_response(reason=@Ai.ToolCalls),
  ]
  assert_true(@Ai.should_continue_round(resolved[:]))
}

///|
async test "@Ai.Chat.make_persisted get / get_or_create / generate_text" {
  let clock = @Concurrent.Clock::fake(start_ms=1000L)
  let store = @Persistence.KeyValueStore::memory()
  let ids = @Ai.default_id_generator(random=@Concurrent.Random::seeded(1UL))
  let persistence = @Ai.Chat::make_persisted(
    "chats",
    store~,
    clock~,
    id_generator=ids,
  )
  try {
    ignore(persistence.get("missing"))
    fail("expected ChatNotFoundError")
  } catch {
    @Ai.NotFound(_) => ()
    e => fail("unexpected error: \{e}")
  }
  let created = persistence.get_or_create("conv-1")
  assert_eq(created.id(), "conv-1")
  assert_eq(created.history().content.length(), 0)
  let again = persistence.get("conv-1")
  assert_eq(again.history().content.length(), 0)
  let model = scripted_echo("pong")
  let response = created.generate_text_from(model, "ping")
  assert_eq(response.text(), "pong")
  let loaded = persistence.get("conv-1")
  assert_eq(loaded.history().content.length(), 2)
  assert_eq(loaded.history().plain_text().contains("pong"), true)
  let assistant = loaded.history().content[1]
  let message_id = match
    assistant.options().get(@Ai.persisted_chat_options_key) {
    Some(Object(m)) =>
      match m.get("messageId") {
        Some(String(id)) => id
        _ => fail("missing messageId")
      }
    _ => fail("missing persisted options")
  }
  assert_true(message_id.has_prefix("id_"))
}

///|
async test "@Ai.Chat.make_persisted honors TTL expiry" {
  let clock = @Concurrent.Clock::fake(start_ms=0L)
  let persistence = @Ai.Chat::make_persisted(
    "ttl",
    store=@Persistence.KeyValueStore::memory(),
    clock~,
  )
  let chat = persistence.get_or_create(
    "short",
    time_to_live=@Concurrent.Duration::millis(10L),
  )
  ignore(chat.generate_text_from(scripted_echo("hi"), "hey"))
  ignore(persistence.get("short"))
  clock.advance_ms(11L)
  try {
    ignore(persistence.get("short"))
    fail("expected expiry to raise ChatNotFoundError")
  } catch {
    @Ai.NotFound(_) => ()
    e => fail("unexpected error: \{e}")
  }
}

///|
async test "@Ai.Chat.layer_persisted provides ChatPersistence" {
  let layer : @Layer.Layer[String] = @Ai.Chat::layer_persisted("layer-store")
  let (outcome, _cause) = @Layer.with_layer(layer, async fn(ctx) {
    let service = ctx.get(@Ai.ChatPersistence::tag()).unwrap()
    assert_eq(service.store_id(), "layer-store")
    let chat = service.get_or_create("a")
    assert_eq(chat.id(), "a")
    @Concurrent.Outcome::Success(())
  })
  ignore(expect_success(outcome))
}

///|
fn reusable_echo(text : String) -> @Ai.LanguageModel {
  @Ai.LanguageModel::make(fn(_request) {
    [@Ai.text_response(text~), @Ai.finish_response()]
  })
}

///|
async test "AgUiServer HttpApi/SSE mount streams RUN_STARTED and RUN_FINISHED" {
  let model = reusable_echo("hello")
  let layer = @Ai.layer_http("/agent")
  let builder = layer.mount(fn(
    input,
  ) -> @Stream.Stream[@Ai.AgUiEvent, @Ai.AiError] {
    @Ai.from_stream_parts(
      model.stream_text(@Ai.GenerateOptions::make(prompt=@Ai.to_prompt(input))),
    )
  })
  assert_eq(layer.cache_control, "no-cache")
  let raw = builder.to_router().to_client()
  let input = @Ai.RunAgentInput::make(thread_id="t1", run_id="r1", messages=[
    @Ai.User(id="u", content=@Ai.Text("hi"), metadata=None),
  ])
  let resp = expect_success(
    raw.post(
      "http://localhost:3000/agent",
      body=@Http.HttpBody::json(input.to_json()),
    ),
  )
  assert_eq(resp.status, 200)
  assert_eq(resp.headers.get("content-type"), Some("text/event-stream"))
  assert_eq(resp.headers.get("cache-control"), Some("no-cache"))
  let text = expect_success(resp.text())
  assert_true(text.contains("RUN_STARTED"))
  assert_true(text.contains("RUN_FINISHED"))
  assert_true(text.contains("\"threadId\":\"t1\""))
  let client = @HttpApi.HttpApiTest::make(builder)
  let stream = expect_success(
    client.call_stream(
      layer.run_endpoint(),
      path=(),
      url_params=(),
      headers=(),
      payload=input,
    ),
  )
  let events = expect_success(stream.run_collect())
  assert_eq(events[0].event_type(), "RUN_STARTED")
  assert_eq(events[events.length() - 1].event_type(), "RUN_FINISHED")
}

///|
async test "AgUiServer HttpApi rejects an invalid body with 400" {
  let builder = @Ai.layer_http("/agent").mount(fn(
    _input,
  ) -> @Stream.Stream[@Ai.AgUiEvent, Unit] {
    @Stream.Stream::empty()
  })
  let raw = builder.to_router().to_client()
  let resp = expect_success(
    raw.post(
      "http://localhost:3000/agent",
      body=@Http.HttpBody::json(Json::object({ "not": Json::string("input") })),
    ),
  )
  assert_eq(resp.status, 400)
}

///|
async test "AgUiServer mount_agent rejects conflicting frontend tools with 400" {
  let toolkit = server_echo_tool()
  let agent = @Ai.agent(toolkit)
  let model = scripted_echo("x")
  let builder = @Ai.layer_http("/agent").mount_agent(agent, model)
  let input = @Ai.RunAgentInput::make(
    thread_id="t",
    run_id="r",
    messages=[@Ai.User(id="u", content=@Ai.Text("hi"), metadata=None)],
    tools=[
      {
        name: "echo",
        description: "frontend",
        parameters: None,
        metadata: None,
      },
    ],
  )
  let raw = builder.to_router().to_client()
  let resp = expect_success(
    raw.post(
      "http://localhost:3000/agent",
      body=@Http.HttpBody::json(input.to_json()),
    ),
  )
  assert_eq(resp.status, 400)
}

///|
async test "AgUiServer agent_stream reports pending client tool calls on RUN_FINISHED" {
  let model = @Ai.LanguageModel::scripted([
    [
      @Ai.tool_call_response(
        id="pending-1",
        name="frontend",
        params=Json::object({}),
      ),
      @Ai.finish_response(reason=@Ai.ToolCalls),
    ],
  ])
  let agent = @Ai.agent(@Ai.Toolkit::make([]), max_steps=2)
  let input = @Ai.RunAgentInput::make(
    thread_id="t",
    run_id="r",
    messages=[@Ai.User(id="u", content=@Ai.Text("hi"), metadata=None)],
    tools=[
      { name: "frontend", description: "ui", parameters: None, metadata: None, },
    ],
  )
  let events = expect_success(
    @Ai.agent_stream(agent, input, model).run_collect(),
  )
  let last = events[events.length() - 1]
  match last {
    @Ai.RunFinished(outcome~, ..) => {
      assert_true(outcome is Some(_))
      let text = outcome.unwrap().stringify()
      assert_true(text.contains("pending-1"))
    }
    _ => fail("expected RUN_FINISHED, got \{last.event_type()}")
  }
}

///|
async test "PersistedChat stream_text surfaces save failure as Defect" {
  let set_calls : Ref[Int32] = { val: 0, }
  let failing_store = @Persistence.KeyValueStore::make_string_only(
    get=_ => Success(None),
    set=(_, _) => {
      set_calls.val = set_calls.val + 1
      if set_calls.val == 1 {
        Success(())
      } else {
        Failure(@Persistence.StoreError::BackendError("kv write boom"))
      }
    },
    remove=_ => Success(false),
    keys=() => Success([]),
    clear=() => Success(()),
  )
  let persistence = @Ai.Chat::make_persisted("fail-store", store=failing_store)
  let persisted = persistence.get_or_create("chat-fail-save")
  let model = scripted_echo("hello")
  let outcome = persisted
    .stream_text(
      model,
      @Ai.GenerateOptions::make(prompt=@Ai.Prompt::make("hi")),
    )
    .run_collect()
  match outcome {
    Defect(d) => assert_true(d.to_string().contains("kv write boom"))
    Success(_) => fail("expected Defect when save fails, got Success")
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("expected Defect when save fails, got Failure: \{e}")
    Interrupted(_) | InterruptedWithCleanup(_, _) =>
      fail("expected Defect when save fails, got Interrupted")
  }
}

///|
async test "ChatPersistence propagates cancellation instead of ChatPersistenceError on Interrupted" {
  let started : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let blocking_store = @Persistence.KeyValueStore::make_string_only(
    get=async fn(_) {
      started.put(())
      @async.protect_from_cancel(() => @async.sleep(30))
      Interrupted(UserRequested("kv get cancelled"))
    },
    set=(_, _) => Success(()),
    remove=_ => Success(false),
    keys=() => Success([]),
    clear=() => Success(()),
  )
  let persistence = @Ai.Chat::make_persisted("test-store", store=blocking_store)
  let caught_persist_err : Ref[Bool] = { val: false, }
  let completed : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      try {
        ignore(persistence.get("c1"))
        completed.val = true
      } catch {
        _ => caught_persist_err.val = true
      }
    })
    started.get()
    task.cancel()
  })
  assert_false(caught_persist_err.val)
  assert_false(completed.val)
}
