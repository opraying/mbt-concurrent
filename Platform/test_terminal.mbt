/// - **Overlay**: raii-async — Scriptable in-memory Terminal for tests (Effect `testing/TestTerminal`).

///|
/// A scriptable in-memory `Terminal` for tests (Effect `testing/TestTerminal`).
///
/// Input is fed with `input_text` / `input_key` at any time, and `output`
/// returns everything displayed. The oldest active reader (`read_input` or
/// `read_line`) receives input until a quit key (Escape, Ctrl+C, Ctrl+D),
/// until `end_input` is called, or until its scope closes; input it did not
/// consume goes back to the next reader. A terminal made with `open=false`
/// (the default) ends each reader once the queued input is drained, like a
/// finished script; with `open=true` readers wait for more input until
/// `end_input`.
pub struct TestTerminal {
  priv terminal_val : Terminal
  priv state : TestTerminalState
}

///|
priv struct TestTerminalState {
  mut open : Bool
  mut script : Array[UserInput]
  readers : Array[@State.Queue[UserInput, Unit]]
  output : Array[String]
}

///|
fn test_terminal_is_quit(input : UserInput) -> Bool {
  let key = input.key
  key.name == "escape" || (key.ctrl && (key.name == "c" || key.name == "d"))
}

///|
fn test_terminal_key(
  name : String,
  ctrl~ : Bool = false,
  meta~ : Bool = false,
  shift~ : Bool = false,
) -> UserInput {
  let mut count = 0
  for _ in name {
    count = count + 1
  }
  {
    input: if count == 1 {
      Some(name)
    } else {
      None
    },
    key: { name, ctrl, meta, shift, },
  }
}

///|
/// Hand queued input to the readers, oldest first.
fn TestTerminalState::deliver(self : TestTerminalState) -> Unit {
  while self.readers.length() > 0 {
    let reader = self.readers[0]
    let mut quit : Int32? = None
    for i, input in self.script {
      if test_terminal_is_quit(input) {
        quit = Some(i)
        break
      }
    }
    let n = match quit {
      Some(i) => i + 1
      None => self.script.length()
    }
    for i in 0..<n {
      ignore(reader.try_offer(self.script[i]))
    }
    self.script = self.script[n:].to_owned()
    if quit is None && self.open {
      return
    }
    ignore(reader.end())
    ignore(self.readers.remove(0))
  }
}

///|
fn TestTerminalState::acquire(
  self : TestTerminalState,
) -> @State.Queue[UserInput, Unit] {
  let reader : @State.Queue[UserInput, Unit] = @State.Queue::unbounded()
  self.readers.push(reader)
  self.deliver()
  reader
}

///|
/// Detach a reader and put the input it did not consume back in front.
fn TestTerminalState::release(
  self : TestTerminalState,
  reader : @State.Queue[UserInput, Unit],
) -> Unit {
  let unread = reader.clear()
  for i, r in self.readers {
    if physical_equal(r, reader) {
      ignore(self.readers.remove(i))
      break
    }
  }
  ignore(reader.end())
  self.script = unread + self.script
  self.deliver()
}

///|
/// A scriptable test terminal of `columns` x `rows` (default 80 x 24). With
/// `open=true` readers wait for more input until `end_input`; by default they
/// end once the queued input is drained.
pub fn TestTerminal::make(
  columns~ : Int32 = 80,
  rows~ : Int32 = 24,
  open~ : Bool = false,
) -> TestTerminal {
  let state : TestTerminalState = { open, script: [], readers: [], output: [], }
  let terminal = Terminal::make({
    columns: () => columns,
    rows: () => rows,
    size: scope => {
      let q : @State.Queue[TerminalSize, Unit] = @State.Queue::unbounded()
      ignore(q.try_offer({ columns, rows, }))
      ignore(
        scope.add_finalizer("TestTerminal.size", _ => {
          ignore(q.end())
          Ok(())
        }),
      )
      q.as_dequeue()
    },
    read_input: scope => {
      let reader = state.acquire()
      ignore(
        scope.add_finalizer("TestTerminal.read_input", _ => {
          state.release(reader)
          Ok(())
        }),
      )
      reader.as_dequeue()
    },
    read_line: () => {
      let reader = state.acquire()
      defer state.release(reader)
      let line = StringBuilder()
      while true {
        match reader.take() {
          Value(input) => {
            if test_terminal_is_quit(input) {
              return Err(QuitError("quit"))
            }
            if input.key.name == "enter" || input.key.name == "return" {
              return Ok(line.to_string())
            }
            if input.input is Some(s) {
              line.write_string(s)
            }
          }
          _ => break
        }
      }
      let text = line.to_string()
      if text.is_empty() {
        Err(QuitError("end of input"))
      } else {
        Ok(text)
      }
    },
    display: text => state.output.push(text),
  })
  { terminal_val: terminal, state, }
}

///|
/// The `Terminal` service backed by this test terminal.
pub fn TestTerminal::terminal(self : TestTerminal) -> Terminal {
  self.terminal_val
}

///|
let test_terminal_tag : @Layer.ServiceTag[TestTerminal] = @Layer.ServiceTag::new(
  "Platform.TestTerminal",
)

///|
/// Service tag under which `TestTerminal::layer` also provides the test
/// terminal itself, so a test can script it (`input_text`, `input_key`,
/// `end_input`, `output`) from the built context. Effect reads it back from
/// the `Terminal` service instead.
pub fn TestTerminal::tag() -> @Layer.ServiceTag[TestTerminal] {
  test_terminal_tag
}

///|
/// Layer providing a fresh test terminal of `columns` x `rows` (default
/// 80 x 24, `open` as in `make`) as the `Terminal` service, and as itself
/// under `TestTerminal::tag()` (Effect `TestTerminal.layer(options)`). Each
/// build makes a new terminal with an empty script. To provide an existing
/// test terminal, use `test_terminal.terminal().layer()`.
pub fn[E] TestTerminal::layer(
  columns~ : Int32 = 80,
  rows~ : Int32 = 24,
  open~ : Bool = false,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_context(fn(_input, _scope) {
    let test_terminal = TestTerminal::make(columns~, rows~, open~)
    Success(
      @Layer.Context::make(Terminal::tag(), test_terminal.terminal()).add(
        test_terminal_tag, test_terminal,
      ),
    )
  })
}

///|
/// Queue `text` as key presses, one per character; `\n` is `enter` and
/// `\r` is `return` (Effect `TestTerminal.inputText`).
pub fn TestTerminal::input_text(self : TestTerminal, text : String) -> Unit {
  for c in text {
    let name = match c {
      '\n' => "enter"
      '\r' => "return"
      _ => c.to_string()
    }
    self.state.script.push(test_terminal_key(name))
  }
  self.state.deliver()
}

///|
/// Queue one key press named `name` (`"enter"`, `"escape"`, `"up"`, `"a"`,
/// ...) with modifiers (Effect `TestTerminal.inputKey`). A one-character name
/// also carries that character as input.
pub fn TestTerminal::input_key(
  self : TestTerminal,
  name : String,
  ctrl~ : Bool = false,
  meta~ : Bool = false,
  shift~ : Bool = false,
) -> Unit {
  self.state.script.push(test_terminal_key(name, ctrl~, meta~, shift~))
  self.state.deliver()
}

///|
/// Close the input: readers end once the queued input is drained (Effect
/// `TestTerminal.endInput`).
pub fn TestTerminal::end_input(self : TestTerminal) -> Unit {
  self.state.open = false
  self.state.deliver()
}

///|
/// Every text displayed so far, in order (Effect `TestTerminal.output`).
pub fn TestTerminal::output(self : TestTerminal) -> Array[String] {
  self.state.output.copy()
}
