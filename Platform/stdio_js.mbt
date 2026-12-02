/// - **Overlay**: raii-async — JS target stub for live `Stdio` and `Terminal` reporting `PlatformError` `Unsupported`.

///|
fn js_stdio_unsupported(
  module_name : String,
  method_name : String,
) -> PlatformError {
  PlatformError::unsupported(
    module_name~,
    method_name~,
    description="live standard IO is not supported on the js target",
  )
}

///|
/// Live `Stdio` service backed by `moonbitlang/core/async/stdio` and `@env.args()` on
/// `native` and `wasm` (on `js`, stream/sink IO fails with `PlatformError` `Unsupported`).
pub fn Stdio::live() -> Stdio {
  Stdio::make({
    args: () => @env.args(),
    stdin_is_terminal: () => false,
    stdout_is_terminal: () => false,
    stderr_is_terminal: () => false,
    stdin: () => @Stream.Stream::fail(js_stdio_unsupported("Stdio", "stdin")),
    stdout: () => @Stream.Sink::fail(js_stdio_unsupported("Stdio", "stdout")),
    stderr: () => @Stream.Sink::fail(js_stdio_unsupported("Stdio", "stderr")),
  })
}

///|
/// A layer providing `Stdio::live()` under `Stdio::tag()`.
pub fn[E] Stdio::layer_live() -> @Layer.Layer[E] {
  Stdio::live().layer()
}

///|
/// Live `Terminal` service backed by `moonbitlang/core/async/stdio` on `native` and `wasm`
/// (on `js`, `display` fails with `Unsupported` and `read_line` returns `QuitError`).
pub fn Terminal::live() -> Terminal {
  Terminal::make({
    columns: () => 80,
    rows: () => 24,
    size: scope => {
      let q : @State.Queue[TerminalSize, Unit] = @State.Queue::unbounded()
      ignore(q.try_offer({ columns: 80, rows: 24, }))
      ignore(
        scope.add_finalizer("Terminal.size", _ => {
          ignore(q.end())
          Ok(())
        }),
      )
      q.as_dequeue()
    },
    read_input: scope => {
      let q : @State.Queue[UserInput, Unit] = @State.Queue::unbounded()
      ignore(q.end())
      ignore(
        scope.add_finalizer("Terminal.read_input", _ => {
          ignore(q.shutdown())
          Ok(())
        }),
      )
      q.as_dequeue()
    },
    read_line: () => {
      Err(QuitError("live terminal is not supported on the js target"))
    },
    display: _ => raise js_stdio_unsupported("Terminal", "display"),
  })
}

///|
/// A layer providing `Terminal::live()` under `Terminal::tag()`.
pub fn[E] Terminal::layer_live() -> @Layer.Layer[E] {
  Terminal::live().layer()
}
