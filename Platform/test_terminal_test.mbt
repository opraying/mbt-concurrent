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
