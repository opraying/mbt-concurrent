// Effect 4.2.0 testing/TestTerminal.

///|
async test "TestTerminal feeds scripted keys to read_line and records output" {
  let tt = @Platform.TestTerminal::make()
  let terminal = tt.terminal()
  tt.input_text("hello\nworld")
  tt.input_key("enter")
  guard terminal.read_line() is Success(first) else { fail("first line") }
  guard terminal.read_line() is Success(second) else { fail("second line") }
  assert_eq((first, second), ("hello", "world"))
  // Closed and drained: no more lines
  guard terminal.read_line() is Failure(_) else { fail("expected quit") }
  guard terminal.display("a") is Success(_) else { fail("display") }
  guard terminal.display("b") is Success(_) else { fail("display") }
  assert_eq(tt.output(), ["a", "b"])
  guard terminal.columns() is Success(80) else { fail("columns") }
}

///|
async test "TestTerminal quit keys end read_line, and an unfinished line is returned at end of input" {
  let tt = @Platform.TestTerminal::make(columns=100, rows=30)
  let terminal = tt.terminal()
  tt.input_text("ab")
  tt.input_key("c", ctrl=true)
  tt.input_text("rest")
  guard terminal.read_line() is Failure(_) else { fail("ctrl+c should quit") }
  guard terminal.read_line() is Success(line) else { fail("partial line") }
  assert_eq(line, "rest")
  guard terminal.rows() is Success(30) else { fail("rows") }
}

///|
async test "TestTerminal read_input delivers keys and returns unread input to the next reader" {
  let tt = @Platform.TestTerminal::make(open=true)
  let terminal = tt.terminal()
  tt.input_key("up")
  tt.input_key("x", shift=true)
  let scope = @Async.AsyncScope::new()
  guard terminal.read_input(scope) is Success(inputs) else {
    fail("read_input")
  }
  guard inputs.take() is Value(up) else { fail("up") }
  assert_eq(up.key.name, "up")
  assert_eq(up.input, None)
  // The scope closes with "x" unread: the next reader receives it
  ignore(scope.close_sequential(Succeeded, 1000))
  tt.end_input()
  guard terminal.read_line() is Success(line) else { fail("line") }
  assert_eq(line, "x")
}

///|
async test "TestTerminal open=true wakes a pending read_line, quit keys fail partial lines" {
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
async test "TestTerminal::layer(columns, rows, open) provides a fresh Terminal and the TestTerminal" {
  let layer : @Layer.Layer[String] = @Platform.TestTerminal::layer(
    columns=120,
    rows=40,
    open=true,
  )
  let scope = @Async.AsyncScope::new()
  guard layer.build_scoped(scope) is ExitSuccess(ctx) else {
    fail("layer build failed")
  }
  guard ctx.get(@Platform.Terminal::tag()) is Some(terminal) &&
    ctx.get(@Platform.TestTerminal::tag()) is Some(tt) else {
    fail("missing Terminal or TestTerminal")
  }
  guard terminal.columns() is Success(120) else { fail("columns") }
  guard terminal.rows() is Success(40) else { fail("rows") }
  // open: a reader waits for scripted input until end_input
  @async.with_task_group(tg => {
    let line = tg.spawn(() => terminal.read_line())
    @async.pause()
    tt.input_text("Ada\n")
    assert_eq(line.wait(), Success("Ada"))
  })
  guard terminal.display("shown") is Success(_) else { fail("display") }
  assert_eq(tt.output(), ["shown"])
  tt.end_input()
  assert_true(terminal.read_line() is Failure(_))
  // every build gets its own terminal and script
  let scope2 = @Async.AsyncScope::new()
  guard layer.build_scoped(scope2) is ExitSuccess(ctx2) &&
    ctx2.get(@Platform.TestTerminal::tag()) is Some(tt2) else {
    fail("second build failed")
  }
  assert_eq(tt2.output(), [])
  // defaults: 80 x 24, closed input
  let scope3 = @Async.AsyncScope::new()
  guard (@Platform.TestTerminal::layer() : @Layer.Layer[String]).build_scoped(
      scope3,
    )
    is ExitSuccess(ctx3) &&
    ctx3.get(@Platform.Terminal::tag()) is Some(t3) else {
    fail("default build failed")
  }
  guard t3.columns() is Success(80) && t3.rows() is Success(24) else {
    fail("default size")
  }
  assert_true(t3.read_line() is Failure(_))
  for s in [scope, scope2, scope3] {
    ignore(s.close_sequential(Succeeded, 1000))
  }
}
