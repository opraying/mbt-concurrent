///|
async test "TestTerminal: scripted read_line, sequential readers, quit keys, and output capture" {
  let tt = @Platform.TestTerminal::make(columns=100, rows=30)
  let term = tt.terminal()
  assert_eq(term.columns(), Success(100))
  assert_eq(term.rows(), Success(30))
  tt.input_text("hello\nworld")
  assert_eq(term.read_line(), Success("hello"))
  // Partial line before EOF returns the partial text
  assert_eq(term.read_line(), Success("world"))
  // Empty input at EOF fails with QuitError
  assert_true(term.read_line() is Failure(_))
  // Display captures chunks in order
  ignore(term.display("Prompt: "))
  ignore(term.display("ok\n"))
  assert_eq(tt.output(), ["Prompt: ", "ok\n"])
}

///|
async test "TestTerminal: open=true streams input until end_input and handles quit keys" {
  let tt = @Platform.TestTerminal::make(open=true)
  let term = tt.terminal()
  let mut line_res : @Concurrent.Outcome[String, @Platform.QuitError] = Failure(
    QuitError("unset"),
  )
  @async.with_task_group(tg => {
    let task = tg.spawn(() => term.read_line())
    @async.pause()
    tt.input_text("Ada\n")
    line_res = task.wait()
  })
  assert_eq(line_res, Success("Ada"))
  // Escape fails read_line even after partial input
  tt.input_text("partial")
  tt.input_key("escape")
  assert_true(term.read_line() is Failure(_))
  // Ctrl+C ends reader and returns QuitError
  tt.input_key("c", ctrl=true)
  assert_true(term.read_line() is Failure(_))
  // Closing open terminal causes empty read_line to return QuitError
  tt.end_input()
  assert_true(term.read_line() is Failure(_))
}

///|
async test "TestTerminal::layer provides both Terminal::tag() and TestTerminal::tag()" {
  let layer : @Layer.Layer[String] = @Platform.TestTerminal::layer(
    columns=90,
    rows=25,
  )
  let (out, _) = @Layer.with_layer(layer, async fn(ctx) {
    let tt = ctx.get(@Platform.TestTerminal::tag()).unwrap()
    let term = ctx.get(@Platform.Terminal::tag()).unwrap()
    tt.input_text("layer-ok\n")
    ignore(term.display("hi"))
    match term.read_line() {
      Success(line) => Success((line, tt.output()))
      Failure(e) => Failure(e.message())
      _ => Failure("unexpected")
    }
  })
  assert_eq(out, Success(("layer-ok", ["hi"])))
}
