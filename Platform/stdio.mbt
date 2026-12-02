/// - **Overlay**: raii-async — Effect-v4 `Stdio` and `Terminal` services with streaming stdin/stdout/stderr, line reading, interactive input queues, and in-memory test harnesses.

///|
/// Primitive operations backing a `Stdio` service (Effect `Stdio.make`).
pub(all) struct StdioImpl {
  args : async () -> Array[String]
  stdin_is_terminal : async () -> Bool
  stdout_is_terminal : async () -> Bool
  stderr_is_terminal : async () -> Bool
  stdin : () -> @Stream.Stream[Bytes, PlatformError]
  stdout : () -> @Stream.Sink[Unit, Bytes, PlatformError]
  stderr : () -> @Stream.Sink[Unit, Bytes, PlatformError]
}

///|
/// Process standard I/O service (Effect `Stdio`): command-line arguments, terminal
/// detection, byte/string/line streams for `stdin`, and byte/string sinks for `stdout`
/// and `stderr`.
pub struct Stdio {
  priv ops : StdioImpl
}

///|
/// Construct a `Stdio` service from concrete backend operations (Effect `Stdio.make`).
pub fn Stdio::make(ops : StdioImpl) -> Stdio {
  { ops, }
}

///|
/// Command-line arguments passed to the process.
pub async fn Stdio::args(
  self : Stdio,
) -> @Concurrent.Outcome[Array[String], PlatformError] noraise {
  pf_run("Stdio", "args", None, () => Success((self.ops.args)()))
}

///|
/// Whether standard input is attached to an interactive terminal.
pub async fn Stdio::stdin_is_terminal(
  self : Stdio,
) -> @Concurrent.Outcome[Bool, PlatformError] noraise {
  pf_run("Stdio", "stdin_is_terminal", None, () => {
    Success((self.ops.stdin_is_terminal)())
  })
}

///|
/// Whether standard output is attached to an interactive terminal.
pub async fn Stdio::stdout_is_terminal(
  self : Stdio,
) -> @Concurrent.Outcome[Bool, PlatformError] noraise {
  pf_run("Stdio", "stdout_is_terminal", None, () => {
    Success((self.ops.stdout_is_terminal)())
  })
}

///|
/// Whether standard error is attached to an interactive terminal.
pub async fn Stdio::stderr_is_terminal(
  self : Stdio,
) -> @Concurrent.Outcome[Bool, PlatformError] noraise {
  pf_run("Stdio", "stderr_is_terminal", None, () => {
    Success((self.ops.stderr_is_terminal)())
  })
}

///|
/// Stream of raw byte chunks read from standard input.
pub fn Stdio::stdin(self : Stdio) -> @Stream.Stream[Bytes, PlatformError] {
  (self.ops.stdin)()
}

///|
/// Stream of UTF-8 decoded text chunks read from standard input.
pub fn Stdio::stdin_string(
  self : Stdio,
) -> @Stream.Stream[String, PlatformError] {
  self
  .stdin()
  .decode_utf8(on_invalid=msg => {
    PlatformError::system_error(
      InvalidData,
      module_name="Stdio",
      method_name="stdin_string",
      description=msg,
    )
  })
}

///|
/// Stream of newline-delimited lines read from standard input.
pub fn Stdio::stdin_lines(
  self : Stdio,
) -> @Stream.Stream[String, PlatformError] {
  self.stdin_string().split_lines()
}

///|
/// Sink that writes raw byte chunks to standard output.
pub fn Stdio::stdout(self : Stdio) -> @Stream.Sink[Unit, Bytes, PlatformError] {
  (self.ops.stdout)()
}

///|
/// Sink that writes UTF-8 strings to standard output.
pub fn Stdio::stdout_string(
  self : Stdio,
) -> @Stream.Sink[Unit, String, PlatformError] {
  self.stdout().contramap(s => @utf8.encode(s[:]))
}

///|
/// Sink that writes raw byte chunks to standard error.
pub fn Stdio::stderr(self : Stdio) -> @Stream.Sink[Unit, Bytes, PlatformError] {
  (self.ops.stderr)()
}

///|
/// Sink that writes UTF-8 strings to standard error.
pub fn Stdio::stderr_string(
  self : Stdio,
) -> @Stream.Sink[Unit, String, PlatformError] {
  self.stderr().contramap(s => @utf8.encode(s[:]))
}

///|
/// Write a single UTF-8 string to standard output.
pub async fn Stdio::write_stdout(
  self : Stdio,
  text : StringView,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  @Stream.Stream::succeed(@utf8.encode(text)).run(self.stdout())
}

///|
/// Write a single UTF-8 string to standard error.
pub async fn Stdio::write_stderr(
  self : Stdio,
  text : StringView,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  @Stream.Stream::succeed(@utf8.encode(text)).run(self.stderr())
}

///|
/// Inspection handle returned alongside `Stdio::memory()` for reading captured output.
pub struct StdioMemoryHandle {
  priv stdout_buf : Array[Byte]
  priv stderr_buf : Array[Byte]
}

///|
/// All raw bytes written to the in-memory `stdout` sink so far.
pub fn StdioMemoryHandle::stdout_bytes(self : StdioMemoryHandle) -> Bytes {
  Bytes::from_array(self.stdout_buf)
}

///|
/// All UTF-8 text written to the in-memory `stdout` sink so far (lossy on invalid bytes).
pub fn StdioMemoryHandle::stdout_string(self : StdioMemoryHandle) -> String {
  @utf8.decode_lossy(self.stdout_bytes()[:])
}

///|
/// All raw bytes written to the in-memory `stderr` sink so far.
pub fn StdioMemoryHandle::stderr_bytes(self : StdioMemoryHandle) -> Bytes {
  Bytes::from_array(self.stderr_buf)
}

///|
/// All UTF-8 text written to the in-memory `stderr` sink so far (lossy on invalid bytes).
pub fn StdioMemoryHandle::stderr_string(self : StdioMemoryHandle) -> String {
  @utf8.decode_lossy(self.stderr_bytes()[:])
}

///|
/// Clear all captured `stdout` and `stderr` bytes.
pub fn StdioMemoryHandle::clear(self : StdioMemoryHandle) -> Unit {
  self.stdout_buf.clear()
  self.stderr_buf.clear()
}

///|
fn stdio_memory_sink(
  buf : Array[Byte],
) -> @Stream.Sink[Unit, Bytes, PlatformError] {
  @Stream.Sink::for_each(chunk => {
    for b in chunk {
      buf.push(b)
    }
    Success(())
  })
}

///|
/// Create an in-memory `Stdio` service and an inspection handle capturing everything
/// written to `stdout` and `stderr`. Works identically across `native`, `wasm` and `js`.
pub fn Stdio::memory(
  args~ : ArrayView[String] = [],
  stdin_chunks~ : ArrayView[Bytes] = [],
  stdin_is_terminal~ : Bool = false,
  stdout_is_terminal~ : Bool = false,
  stderr_is_terminal~ : Bool = false,
) -> (Stdio, StdioMemoryHandle) {
  let saved_args = args.to_owned()
  let saved_stdin = stdin_chunks.to_owned()
  let handle : StdioMemoryHandle = { stdout_buf: [], stderr_buf: [], }
  let svc = Stdio::make({
    args: () => saved_args.copy(),
    stdin_is_terminal: () => stdin_is_terminal,
    stdout_is_terminal: () => stdout_is_terminal,
    stderr_is_terminal: () => stderr_is_terminal,
    stdin: () => @Stream.Stream::from_view(saved_stdin[:]),
    stdout: () => stdio_memory_sink(handle.stdout_buf),
    stderr: () => stdio_memory_sink(handle.stderr_buf),
  })
  (svc, handle)
}

///|
let stdio_service_tag : @Layer.ServiceTag[Stdio] = @Layer.ServiceTag::new(
  "Platform.Stdio",
)

///|
/// The `@Layer.ServiceTag` under which `Stdio` is registered in a `@Layer.Context`.
pub fn Stdio::tag() -> @Layer.ServiceTag[Stdio] {
  stdio_service_tag
}

///|
/// A layer providing this `Stdio` service under `Stdio::tag()`.
pub fn[E] Stdio::layer(self : Stdio) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(stdio_service_tag, self)
}

///|
/// Test layer providing a deterministic in-memory `Stdio` (Effect `Stdio.layerTest`).
pub fn[E] Stdio::layer_test(
  args~ : ArrayView[String] = [],
  stdin_chunks~ : ArrayView[Bytes] = [],
  stdin_is_terminal~ : Bool = false,
  stdout_is_terminal~ : Bool = false,
  stderr_is_terminal~ : Bool = false,
) -> @Layer.Layer[E] {
  let (svc, _) = Stdio::memory(
    args~,
    stdin_chunks~,
    stdin_is_terminal~,
    stdout_is_terminal~,
    stderr_is_terminal~,
  )
  svc.layer()
}

///|
/// Terminal dimensions measured in character cells (Effect `Terminal.Size`).
#derive(Eq, @debug.Debug)
pub(all) struct TerminalSize {
  columns : Int32
  rows : Int32
}

///|
/// Keyboard key metadata for low-level terminal input events (Effect `Terminal.Key`).
#derive(Eq, @debug.Debug)
pub(all) struct TerminalKey {
  name : String
  ctrl : Bool
  meta : Bool
  shift : Bool
}

///|
/// A terminal input event containing an optional character and key metadata (Effect
/// `Terminal.UserInput`).
#derive(Eq, @debug.Debug)
pub(all) struct UserInput {
  input : String?
  key : TerminalKey
}

///|
/// Error returned by `Terminal::read_line` when input ends or the user cancels the
/// prompt (Effect `Terminal.QuitError`).
#derive(Eq, @debug.Debug)
pub(all) suberror QuitError {
  QuitError(String)
}

///|
/// Human-readable message describing why terminal input ended.
pub fn QuitError::message(self : QuitError) -> String {
  let QuitError(msg) = self
  msg
}

///|
pub impl Show for QuitError with fn output(self, logger) {
  logger.write_string("QuitError: ")
  logger.write_string(self.message())
}

///|
pub extend QuitError with Show::{output, to_string}

///|
/// Primitive operations backing a `Terminal` service (Effect `Terminal.make`).
pub(all) struct TerminalImpl {
  columns : async () -> Int32
  rows : async () -> Int32
  size : async (@Async.AsyncScope) -> @State.Dequeue[TerminalSize, Unit]
  read_input : async (@Async.AsyncScope) -> @State.Dequeue[UserInput, Unit]
  read_line : async () -> Result[String, QuitError]
  display : async (String) -> Unit
}

///|
/// Interactive terminal service (Effect `Terminal`): dimensions, resize queue, raw input
/// queue, line prompt reading, and displaying text.
pub struct Terminal {
  priv ops : TerminalImpl
}

///|
/// Construct a `Terminal` service from backend operations (Effect `Terminal.make`).
pub fn Terminal::make(ops : TerminalImpl) -> Terminal {
  { ops, }
}

///|
/// Number of character columns currently available on the terminal.
pub async fn Terminal::columns(
  self : Terminal,
) -> @Concurrent.Outcome[Int32, PlatformError] noraise {
  pf_run("Terminal", "columns", None, () => Success((self.ops.columns)()))
}

///|
/// Number of character rows currently available on the terminal.
pub async fn Terminal::rows(
  self : Terminal,
) -> @Concurrent.Outcome[Int32, PlatformError] noraise {
  pf_run("Terminal", "rows", None, () => Success((self.ops.rows)()))
}

///|
/// Subscribe to terminal size updates until `scope` closes.
pub async fn Terminal::size(
  self : Terminal,
  scope : @Async.AsyncScope,
) -> @Concurrent.Outcome[@State.Dequeue[TerminalSize, Unit], PlatformError] noraise {
  pf_run("Terminal", "size", None, () => Success((self.ops.size)(scope)))
}

///|
/// Subscribe to low-level user input events until `scope` closes.
pub async fn Terminal::read_input(
  self : Terminal,
  scope : @Async.AsyncScope,
) -> @Concurrent.Outcome[@State.Dequeue[UserInput, Unit], PlatformError] noraise {
  pf_run("Terminal", "read_input", None, () => {
    Success((self.ops.read_input)(scope))
  })
}

///|
/// Read a single line from the terminal, returning `Failure(QuitError)` on EOF or quit.
/// Cancelling the caller yields `Interrupted`, never `QuitError`, even when the backend
/// reports the interrupted read as an error.
pub async fn Terminal::read_line(
  self : Terminal,
) -> @Concurrent.Outcome[String, QuitError] noraise {
  if @async.is_being_cancelled() {
    return Interrupted(
      UserRequested("Terminal.read_line cancelled before start"),
    )
  }
  match
    (@async.handle_cancellation(() => (self.ops.read_line)()) catch {
      QuitError(msg) => Some(Err(QuitError(msg)))
      err => Some(Err(QuitError(@debug.to_string(err))))
    }) {
    Some(Ok(line)) => Success(line)
    // A backend that catches the cancellation of its blocking read (the live and
    // `from_stdio` backends do) returns an error; the caller was cancelled, not the input.
    Some(Err(_)) if @async.is_being_cancelled() =>
      Interrupted(UserRequested("Terminal.read_line cancelled"))
    Some(Err(q)) => Failure(q)
    None => Interrupted(UserRequested("Terminal.read_line cancelled"))
  }
}

///|
/// Display `text` on the terminal's standard output.
pub async fn Terminal::display(
  self : Terminal,
  text : StringView,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  pf_run("Terminal", "display", None, () => {
    (self.ops.display)(text.to_owned())
    Success(())
  })
}

///|
/// Inspection handle returned alongside `Terminal::memory()` capturing displayed text.
pub struct TerminalMemoryHandle {
  priv chunks : Array[String]
}

///|
/// Individual strings passed to `Terminal::display` in order.
pub fn TerminalMemoryHandle::displayed(
  self : TerminalMemoryHandle,
) -> Array[String] {
  self.chunks.copy()
}

///|
/// Concatenation of all text passed to `Terminal::display`.
pub fn TerminalMemoryHandle::output(self : TerminalMemoryHandle) -> String {
  let sb = StringBuilder()
  for chunk in self.chunks {
    sb.write_string(chunk)
  }
  sb.to_string()
}

///|
/// Clear all recorded displayed strings.
pub fn TerminalMemoryHandle::clear(self : TerminalMemoryHandle) -> Unit {
  self.chunks.clear()
}

///|
/// Create an in-memory `Terminal` seeded with canned `lines` and `inputs` for tests.
pub fn Terminal::memory(
  lines~ : ArrayView[String] = [],
  inputs~ : ArrayView[UserInput] = [],
  columns~ : Int32 = 80,
  rows~ : Int32 = 24,
) -> (Terminal, TerminalMemoryHandle) {
  let line_queue = lines.to_owned()
  let line_idx = Ref(0)
  let saved_inputs = inputs.to_owned()
  let handle : TerminalMemoryHandle = { chunks: [], }
  let svc = Terminal::make({
    columns: () => columns,
    rows: () => rows,
    size: scope => {
      let q : @State.Queue[TerminalSize, Unit] = @State.Queue::unbounded()
      ignore(q.try_offer({ columns, rows, }))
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
      for ev in saved_inputs {
        ignore(q.try_offer(ev))
      }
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
      if line_idx.val < line_queue.length() {
        let s = line_queue[line_idx.val]
        line_idx.val += 1
        Ok(s)
      } else {
        Err(QuitError("end of input"))
      }
    },
    display: text => handle.chunks.push(text),
  })
  (svc, handle)
}

///|
// Lines are split from raw `Stdio::stdin` bytes here rather than through
// `stdin_lines()`: the stream combinators latch any `Halt`, including the
// interrupt a cancelled `read_line` sees, which would end the input for good.
// Splitting on the `\n` / `\r` bytes is UTF-8 safe, and each line is decoded
// whole, so no multi-byte sequence is ever split.
fn terminal_stdio_decode_line(bytes : Array[Byte]) -> String raise QuitError {
  @utf8.decode(Bytes::from_array(bytes)) catch {
    err => {
      let error = PlatformError::system_error(
        InvalidData,
        module_name="Stdio",
        method_name="stdin_string",
        description="invalid UTF-8: \{@debug.to_string(err)}",
      )
      raise QuitError(error.message())
    }
  }
}

///|
/// Build a `Terminal` adapter layered over an existing `Stdio` service.
/// Reads lines incrementally from standard input (split like
/// `stdio.stdin_lines()` on `\n`, `\r` and `\r\n`) without draining stdin to EOF.
///
/// Concurrent `read_line` calls are served one at a time, each receiving a
/// distinct line. Cancelling a `read_line` blocked on input does not end the
/// input: the partial line read so far and later lines go to the next call,
/// provided the stdin `Pull` can be pulled again after an interrupted step (the
/// built-in backends' can). The stdin stream is opened on the first
/// `read_line` inside a task group that ends with that call, so a custom
/// `StdioImpl::stdin` must not rely on background fibers spawned into the
/// opening group.
pub fn Terminal::from_stdio(
  stdio : Stdio,
  columns~ : Int32 = 80,
  rows~ : Int32 = 24,
) -> Terminal {
  let pull_state : Ref[@Stream.Pull[Bytes, PlatformError]?] = { val: None, }
  let pull_scope : Ref[@Async.AsyncScope?] = { val: None, }
  let pending_lines : Array[String] = []
  let pending_idx = Ref(0)
  let line_buf : Array[Byte] = []
  let mid_cr = Ref(false)
  let eof = Ref(false)
  // an input error found after complete lines: reported once they are read
  let deferred_error : Ref[QuitError?] = { val: None, }
  let read_mu = @async.Mutex::Mutex()
  let close_pull = (status : @Concurrent.ExitStatus) => {
    pull_state.val = None
    match pull_scope.val {
      Some(sc) => {
        pull_scope.val = None
        ignore(sc.close_sequential(status, 1000))
      }
      None => ()
    }
  }
  let next_pending = () => {
    let s = pending_lines[pending_idx.val]
    pending_idx.val += 1
    if pending_idx.val == pending_lines.length() {
      pending_lines.clear()
      pending_idx.val = 0
    }
    s
  }
  Terminal::make({
    columns: () => columns,
    rows: () => rows,
    size: scope => {
      let q : @State.Queue[TerminalSize, Unit] = @State.Queue::unbounded()
      ignore(q.try_offer({ columns, rows, }))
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
      read_mu.acquire()
      defer read_mu.release()
      if pending_idx.val < pending_lines.length() {
        return Ok(next_pending())
      }
      if eof.val {
        if deferred_error.val is Some(e) {
          deferred_error.val = None
          return Err(e)
        }
        return Err(QuitError("end of input"))
      }
      let pull = match pull_state.val {
        Some(p) => p
        None => {
          let sc = @Async.AsyncScope::new()
          pull_scope.val = Some(sc)
          let opened : Ref[@Stream.Pull[Bytes, PlatformError]?] = { val: None, }
          @async.with_task_group(tg => {
            opened.val = Some(stdio.stdin().to_pull(sc, tg))
          })
          if @async.is_being_cancelled() {
            // opened (or not) while being cancelled: reopen on the next call
            close_pull(Failed("read_line cancelled"))
            return Err(QuitError("interrupted"))
          }
          match opened.val {
            Some(p) => {
              pull_state.val = Some(p)
              p
            }
            None => {
              eof.val = true
              close_pull(Failed("failed to open stdin stream"))
              return Err(QuitError("end of input"))
            }
          }
        }
      }
      while true {
        match pull.next() {
          Emit(chunk) => {
            let mut invalid : QuitError? = None
            for bytes in chunk {
              for b in bytes {
                if mid_cr.val {
                  mid_cr.val = false
                  if b == b'\n' {
                    continue
                  }
                }
                if b == b'\n' || b == b'\r' {
                  let line = terminal_stdio_decode_line(line_buf) catch {
                    e => {
                      invalid = Some(e)
                      break
                    }
                  }
                  pending_lines.push(line)
                  line_buf.clear()
                  mid_cr.val = b == b'\r'
                } else {
                  line_buf.push(b)
                }
              }
              if invalid is Some(_) {
                break
              }
            }
            if invalid is Some(e) {
              eof.val = true
              line_buf.clear()
              close_pull(Failed("stdin is not valid UTF-8"))
              if pending_idx.val < pending_lines.length() {
                deferred_error.val = Some(e)
                return Ok(next_pending())
              }
              return Err(e)
            }
            if pending_idx.val < pending_lines.length() {
              return Ok(next_pending())
            }
          }
          End => {
            eof.val = true
            close_pull(Succeeded)
            if !line_buf.is_empty() {
              let tail = Ok(terminal_stdio_decode_line(line_buf)) catch {
                e => Err(e)
              }
              line_buf.clear()
              return tail
            }
            return Err(QuitError("end of input"))
          }
          Halt(cause) => {
            if @async.is_being_cancelled() && cause.is_interrupted_only() {
              // this call was cancelled while waiting for input: keep the
              // stream, the partial line and buffered lines for the next call
              return Err(QuitError("interrupted"))
            }
            eof.val = true
            close_pull(Failed("stdin halted"))
            match
              (
                @Concurrent.Outcome::from_cause(cause) :
                @Concurrent.Outcome[Unit, PlatformError]) {
              Failure(err) | FailureWithCleanup(err, _) =>
                return Err(QuitError(err.message()))
              Interrupted(_) | InterruptedWithCleanup(_, _) =>
                return Err(QuitError("interrupted"))
              Defect(d) => return Err(QuitError(d.message))
              Success(_) => return Err(QuitError("end of input"))
            }
          }
        }
      }
      Err(QuitError("end of input"))
    },
    display: text => {
      match stdio.write_stdout(text[:]) {
        Success(_) => ()
        Failure(err) | FailureWithCleanup(err, _) => raise err
        Interrupted(_) | InterruptedWithCleanup(_, _) =>
          raise PlatformError::system_error(
            Unknown,
            module_name="Terminal",
            method_name="display",
            description="interrupted while displaying text",
          )
        Defect(d) =>
          raise PlatformError::system_error(
            Unknown,
            module_name="Terminal",
            method_name="display",
            description=d.message,
          )
      }
    },
  })
}

///|
let terminal_service_tag : @Layer.ServiceTag[Terminal] = @Layer.ServiceTag::new(
  "Platform.Terminal",
)

///|
/// The `@Layer.ServiceTag` under which `Terminal` is registered in a `@Layer.Context`.
pub fn Terminal::tag() -> @Layer.ServiceTag[Terminal] {
  terminal_service_tag
}

///|
/// A layer providing this `Terminal` service under `Terminal::tag()`.
pub fn[E] Terminal::layer(self : Terminal) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(terminal_service_tag, self)
}
