/// - **Overlay**: raii-async — Effect-v4 `testing/TestTerminal`: scripted terminal input and captured display output for deterministic interactive tests.

///|
fn is_quit_key(input : UserInput) -> Bool {
  input.key.name == "escape" ||
  (input.key.ctrl && (input.key.name == "c" || input.key.name == "d"))
}

///|
fn make_key_input(
  name : String,
  ctrl : Bool,
  meta : Bool,
  shift : Bool,
) -> UserInput {
  let input : String? = if name.iter().count() == 1 { Some(name) } else { None }
  { input, key: { name, ctrl, meta, shift, }, }
}

///|
fn make_text_input(ch : Char) -> UserInput {
  if ch == '\n' {
    make_key_input("enter", false, false, false)
  } else if ch == '\r' {
    make_key_input("return", false, false, false)
  } else {
    make_key_input(ch.to_string(), false, false, false)
  }
}

///|
/// A `Terminal` backed by a scripted input queue and display output buffer
/// (Effect `testing/TestTerminal` parity).
///
/// Each reader takes the unread scripted input in order; any input left unread
/// when a reader's scope closes is returned to the front of the script so one
/// script can feed sequential prompts. Escape, Ctrl+C, and Ctrl+D are delivered
/// and then end input for the current reader.
pub struct TestTerminal {
  priv terminal : Terminal
  priv script : Ref[Array[UserInput]]
  priv open : Ref[Bool]
  priv output_buf : Array[String]
  priv deliver : () -> Unit
}

///|
let next_test_terminal_reader_id : Ref[UInt64] = { val: 1UL, }

///|
let test_terminal_service_tag : @Layer.ServiceTag[TestTerminal] = @Layer.ServiceTag::new(
  "Platform.TestTerminal",
)

///|
/// Return the `@Layer.ServiceTag` under which `TestTerminal` is registered in a `@Layer.Context`.
pub fn TestTerminal::tag() -> @Layer.ServiceTag[TestTerminal] {
  test_terminal_service_tag
}

///|
/// Create a `TestTerminal` with fixed dimensions and an empty input script
/// (Effect `TestTerminal.make` parity).
///
/// Input is finite by default (`open=false`); pass `open=true` to keep input
/// open until `end_input()` is called.
pub fn TestTerminal::make(
  columns~ : Int32 = 80,
  rows~ : Int32 = 24,
  open~ : Bool = false,
) -> TestTerminal {
  let script : Ref[Array[UserInput]] = { val: [], }
  let is_open : Ref[Bool] = { val: open, }
  let readers : Array[(UInt64, @State.Queue[UserInput, Unit])] = []
  let output_buf : Array[String] = []
  let deliver = () => {
    while readers.length() > 0 {
      let (_rid, reader) = readers[0]
      let mut quit_idx = -1
      for j in 0..<script.val.length() {
        if is_quit_key(script.val[j]) {
          quit_idx = j
          break
        }
      }
      let take_count = if quit_idx == -1 {
        script.val.length()
      } else {
        quit_idx + 1
      }
      for j in 0..<take_count {
        ignore(reader.try_offer(script.val[j]))
      }
      if take_count > 0 {
        let rest : Array[UserInput] = []
        for j in take_count..<script.val.length() {
          rest.push(script.val[j])
        }
        script.val = rest
      }
      if quit_idx == -1 && is_open.val {
        return
      }
      ignore(reader.end())
      ignore(readers.remove(0))
    }
  }
  let read_input : async (@Async.AsyncScope) -> @State.Dequeue[UserInput, Unit] = scope => {
    let rid = next_test_terminal_reader_id.val
    next_test_terminal_reader_id.val = rid + 1UL
    let reader : @State.Queue[UserInput, Unit] = @State.Queue::unbounded()
    readers.push((rid, reader))
    deliver()
    ignore(
      scope.add_finalizer("TestTerminal.read_input", _ => {
        let unread = reader.clear()
        for idx in 0..<readers.length() {
          if readers[idx].0 == rid {
            ignore(readers.remove(idx))
            break
          }
        }
        ignore(reader.end())
        if unread.length() > 0 {
          let merged = unread
          for item in script.val {
            merged.push(item)
          }
          script.val = merged
        }
        deliver()
        Ok(())
      }),
    )
    reader.as_dequeue()
  }
  let read_line : async () -> Result[String, QuitError] = () => {
    let scope = @Async.AsyncScope::new()
    defer (@async.protect_from_cancel(() => {
      ignore(scope.close_sequential(Succeeded, 1000))
    }) catch {
      _ => ()
    })
    let reader = read_input(scope)
    let sb = StringBuilder()
    for ;; {
      match reader.take() {
        Value(ev) => {
          if is_quit_key(ev) {
            return Err(QuitError("quit"))
          }
          if ev.key.name == "enter" || ev.key.name == "return" {
            return Ok(sb.to_string())
          }
          if ev.input is Some(ch) {
            sb.write_string(ch)
          }
        }
        Done => {
          let line = sb.to_string()
          if line.length() > 0 {
            return Ok(line)
          } else {
            return Err(QuitError("end of input"))
          }
        }
        Failed(_) | Interrupted(_) => return Err(QuitError("end of input"))
      }
    }
  }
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
    read_input,
    read_line,
    display: text => output_buf.push(text),
  })
  { terminal, script, open: is_open, output_buf, deliver, }
}

///|
/// Return the underlying `Terminal` service view for passing to prompts and CLIs.
pub fn TestTerminal::terminal(self : TestTerminal) -> Terminal {
  self.terminal
}

///|
/// Queue one key event per Unicode scalar of `text`, mapping `\n` to `"enter"`
/// and `\r` to `"return"` (Effect `TestTerminal.inputText` parity).
pub fn TestTerminal::input_text(self : TestTerminal, text : StringView) -> Unit {
  for ch in text.iter() {
    self.script.val.push(make_text_input(ch))
  }
  (self.deliver)()
}

///|
/// Queue a single key event on this `TestTerminal` (Effect `TestTerminal.inputKey` parity).
///
/// Only single-character names carry `input: Some(name)`. Escape, Ctrl+C, and Ctrl+D
/// end input for the reader that receives them.
pub fn TestTerminal::input_key(
  self : TestTerminal,
  name : String,
  ctrl~ : Bool = false,
  meta~ : Bool = false,
  shift~ : Bool = false,
) -> Unit {
  self.script.val.push(make_key_input(name, ctrl, meta, shift))
  (self.deliver)()
}

///|
/// End input on an `open=true` `TestTerminal` once all queued input has been read
/// (Effect `TestTerminal.endInput` parity).
pub fn TestTerminal::end_input(self : TestTerminal) -> Unit {
  self.open.val = false
  (self.deliver)()
}

///|
/// Return every chunk passed to `display`, in order (Effect `TestTerminal.output` parity).
pub fn TestTerminal::output(self : TestTerminal) -> Array[String] {
  self.output_buf.copy()
}

///|
/// Create a `@Layer.Layer[E]` providing a fresh `TestTerminal` under both
/// `Terminal::tag()` and `TestTerminal::tag()` (Effect `TestTerminal.layer` parity).
pub fn[E] TestTerminal::layer(
  columns~ : Int32 = 80,
  rows~ : Int32 = 24,
  open~ : Bool = false,
) -> @Layer.Layer[E] {
  @Layer.Layer::from_build(fn(_input, _scope, _memo) {
    let tt = TestTerminal::make(columns~, rows~, open~)
    @Concurrent.Exit::succeed(
      @Layer.Context::empty()
      .add(Terminal::tag(), tt.terminal())
      .add(test_terminal_service_tag, tt),
    )
  })
}
