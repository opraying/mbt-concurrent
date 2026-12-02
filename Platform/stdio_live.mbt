/// - **Overlay**: raii-async — Live `Stdio` and `Terminal` backends wrapping `moonbitlang/core/async/stdio` on `native` and `wasm`.

///|
fn live_stdio_output_sink(
  method_name : String,
  output : @stdio.Output,
) -> @Stream.Sink[Unit, Bytes, PlatformError] {
  @Stream.Sink::for_each(chunk => {
    pf_run("Stdio", method_name, None, () => {
      output.write(chunk[:])
      Success(())
    })
  })
}

///|
fn live_stdio_stdin_stream() -> @Stream.Stream[Bytes, PlatformError] {
  @Stream.Stream::from_pull((_scope, _group) => {
    @Stream.Pull::new(() => {
      match
        (@async.handle_cancellation(() => @stdio.stdin.read()) catch {
          err =>
            return Halt(
              @Concurrent.Cause::fail(
                PlatformError::from_error(
                  err,
                  module_name="Stdio",
                  method_name="stdin",
                ),
              ),
            )
        }) {
        Some(Some(bytes)) => Emit([bytes])
        Some(None) => End
        None =>
          Halt(
            @Concurrent.Cause::interrupt(UserRequested("Stdio.stdin cancelled")),
          )
      }
    })
  })
}

///|
/// Live `Stdio` service backed by `moonbitlang/core/async/stdio` and `@env.args()` on
/// `native` and `wasm` (on `js`, stream/sink IO fails with `PlatformError` `Unsupported`).
/// `moonbitlang/core/async/stdio` exposes no `isatty`, so the `*_is_terminal` checks
/// always report `false`; build a `Stdio::make` with your own detection when needed.
pub fn Stdio::live() -> Stdio {
  Stdio::make({
    args: () => @env.args(),
    stdin_is_terminal: () => false,
    stdout_is_terminal: () => false,
    stderr_is_terminal: () => false,
    stdin: () => live_stdio_stdin_stream(),
    stdout: () => live_stdio_output_sink("stdout", @stdio.stdout),
    stderr: () => live_stdio_output_sink("stderr", @stdio.stderr),
  })
}

///|
/// A layer providing `Stdio::live()` under `Stdio::tag()`.
pub fn[E] Stdio::layer_live() -> @Layer.Layer[E] {
  Stdio::live().layer()
}

///|
fn live_env_int(name : String, fallback : Int32) -> Int32 {
  match @env.get_env_var(name) {
    Some(raw) => {
      let mut acc = 0
      let mut any = false
      for c in raw {
        if c >= '0' && c <= '9' {
          acc = acc * 10 + (c.to_int() - '0'.to_int())
          any = true
          // Reject absurd sizes before `acc` can overflow into a bogus positive value.
          if acc > 100000 {
            return fallback
          }
        } else {
          return fallback
        }
      }
      if any && acc > 0 {
        acc
      } else {
        fallback
      }
    }
    None => fallback
  }
}

///|
/// Live `Terminal` service backed by `moonbitlang/core/async/stdio` on `native` and `wasm`
/// (on `js`, `display` fails with `Unsupported` and `read_line` returns `QuitError`).
pub fn Terminal::live() -> Terminal {
  Terminal::make({
    columns: () => live_env_int("COLUMNS", 80),
    rows: () => live_env_int("LINES", 24),
    size: scope => {
      let q : @State.Queue[TerminalSize, Unit] = @State.Queue::unbounded()
      ignore(
        q.try_offer({
          columns: live_env_int("COLUMNS", 80),
          rows: live_env_int("LINES", 24),
        }),
      )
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
      match
        (@stdio.stdin.text.read_line() catch {
          // Cancellation must propagate to `Terminal::read_line`, not end the input.
          err if @async.is_being_cancelled() => raise err
          err => return Err(QuitError(@debug.to_string(err)))
        }) {
        Some(line) => Ok(line)
        None => Err(QuitError("end of input"))
      }
    },
    display: text => @stdio.stdout.text.write(text[:]),
  })
}

///|
/// A layer providing `Terminal::live()` under `Terminal::tag()`.
pub fn[E] Terminal::layer_live() -> @Layer.Layer[E] {
  Terminal::live().layer()
}
