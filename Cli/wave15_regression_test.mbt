///|
async test "Command::provide keeps Layer::scoped resources alive until after handler (LIFO)" {
  let events : Array[String] = []
  let tag_a : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("wave15.a")
  let tag_b : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("wave15.b")

  let layer_a : @Layer.Layer[@Cli.CliError] = @Layer.Layer::scoped(
    tag_a,
    _ctx => {
      events.push("acquire-a")
      @Concurrent.Outcome::Success("A")
    },
    (_val, _status) => {
      events.push("release-a")
      Ok(())
    },
  )
  let layer_b : @Layer.Layer[@Cli.CliError] = @Layer.Layer::scoped(
    tag_b,
    _ctx => {
      events.push("acquire-b")
      @Concurrent.Outcome::Success("B")
    },
    (_val, _status) => {
      events.push("release-b")
      Ok(())
    },
  )

  let cmd = @Cli.Command::make(
      "scoped-ok",
      @Cli.Flag::boolean("noop").with_default(false).as_param(),
    )
    .provide(layer_a)
    .provide(layer_b)
    .with_handler((_input, ctx) => {
      let a = ctx.get(tag_a).unwrap_or("")
      let b = ctx.get(tag_b).unwrap_or("")
      events.push("handler:\{a}+\{b}")
      @Concurrent.Outcome::Success(())
    })

  let (stdio, _handle) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
  let out = @Cli.Command::run_with(cmd, [], version="1.0", context=ctx)
  assert_true(out is Success(_))
  assert_eq(events, [
    "acquire-a", "acquire-b", "handler:A+B", "release-b", "release-a",
  ])
}

///|
async test "Command::provide closes scoped layers LIFO even when handler fails" {
  let events : Array[String] = []
  let tag_a : @Layer.ServiceTag[String] = @Layer.ServiceTag::new(
    "wave15.fail.a",
  )
  let tag_b : @Layer.ServiceTag[String] = @Layer.ServiceTag::new(
    "wave15.fail.b",
  )

  let layer_a : @Layer.Layer[@Cli.CliError] = @Layer.Layer::scoped(
    tag_a,
    _ctx => {
      events.push("acquire-a")
      @Concurrent.Outcome::Success("A")
    },
    (_val, _status) => {
      events.push("release-a")
      Ok(())
    },
  )
  let layer_b : @Layer.Layer[@Cli.CliError] = @Layer.Layer::scoped(
    tag_b,
    _ctx => {
      events.push("acquire-b")
      @Concurrent.Outcome::Success("B")
    },
    (_val, _status) => {
      events.push("release-b")
      Ok(())
    },
  )

  let cmd = @Cli.Command::make(
      "scoped-fail",
      @Cli.Flag::boolean("noop").with_default(false).as_param(),
    )
    .provide(layer_a)
    .provide(layer_b)
    .with_handler((_input, _ctx) => {
      events.push("handler-fail")
      @Concurrent.Outcome::Failure(@Cli.CliError::user_error("boom"))
    })

  let (stdio, _handle) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
  let out = @Cli.Command::run_with(cmd, [], version="1.0", context=ctx)
  assert_true(out is Failure(_))
  assert_eq(events, [
    "acquire-a", "acquire-b", "handler-fail", "release-b", "release-a",
  ])
}
