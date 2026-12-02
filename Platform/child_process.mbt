/// - **Overlay**: raii-async — Effect-v4 `ChildProcess` command builder, `ChildProcessHandle`, and `ChildProcessSpawner` service with scoped cancellation-safe process execution and mock spawner support.

///|
/// How a child process's standard input is wired (Effect `ChildProcess.CommandInput`).
#derive(Eq, @debug.Debug)
pub(all) enum CommandInput {
  Pipe
  Inherit
  Ignore
  FromBytes(Bytes)
  FromString(String)
  FromFile(String)
}

///|
/// How a child process's standard output or standard error is wired (Effect
/// `ChildProcess.CommandOutput`).
#derive(Eq, @debug.Debug)
pub(all) enum CommandOutput {
  Pipe
  Inherit
  Ignore
  ToFile(String)
  AppendFile(String)
}

///|
/// Which stream of the left-hand command feeds a piped command's stdin (Effect
/// `ChildProcess.PipeFromOption`).
#derive(Eq, @debug.Debug)
pub(all) enum PipeFrom {
  Stdout
  Stderr
  All
}

///|
/// Configuration for piping one `ChildProcess` into another (Effect
/// `ChildProcess.PipeOptions`).
#derive(Eq, @debug.Debug)
pub(all) struct PipeOptions {
  from : PipeFrom
}

///|
/// Signal sent by `ChildProcessHandle::kill` (the subset of Effect `ChildProcess.Signal`
/// that `moonbitlang/core/async` can deliver).
#derive(Eq, @debug.Debug)
pub(all) enum KillSignal {
  SigTerm
  SigKill
  SigInt
  SigHup
}

///|
/// Description of a single executable invocation (Effect `ChildProcess.StandardCommand`).
#derive(Eq, @debug.Debug)
pub(all) struct StandardCommand {
  program : String
  arguments : Array[String]
  cwd : String?
  env : Map[String, String]
  extend_env : Bool
  stdin : CommandInput
  stdout : CommandOutput
  stderr : CommandOutput
  shell : Bool
}

///|
/// A composable child-process specification: either a `Standard` command or a `Piped`
/// pipeline connecting two commands (Effect `ChildProcess.Command`).
#derive(Eq, @debug.Debug)
pub(all) enum ChildProcess {
  Standard(StandardCommand)
  Piped(ChildProcess, ChildProcess, PipeOptions)
}

///|
/// Construct a `ChildProcess` describing `program` with optional `args`, working
/// directory, environment overrides, stdio routing, and `shell` mode (Effect
/// `ChildProcess.make`).
pub fn ChildProcess::make(
  program : String,
  args~ : ArrayView[String] = [],
  cwd? : String,
  env~ : Map[String, String] = Map([]),
  extend_env~ : Bool = true,
  stdin~ : CommandInput = Pipe,
  stdout~ : CommandOutput = Pipe,
  stderr~ : CommandOutput = Pipe,
  shell~ : Bool = false,
) -> ChildProcess {
  Standard({
    program,
    arguments: args.to_owned(),
    cwd,
    env: env.copy(),
    extend_env,
    stdin,
    stdout,
    stderr,
    shell,
  })
}

///|
fn cp_map_standard(
  cmd : ChildProcess,
  f : (StandardCommand) -> StandardCommand,
) -> ChildProcess {
  match cmd {
    Standard(s) => Standard(f(s))
    Piped(left, right, opts) => Piped(left, cp_map_standard(right, f), opts)
  }
}

///|
fn cp_map_all(
  cmd : ChildProcess,
  f : (StandardCommand) -> StandardCommand,
) -> ChildProcess {
  match cmd {
    Standard(s) => Standard(f(s))
    Piped(left, right, opts) =>
      Piped(cp_map_all(left, f), cp_map_all(right, f), opts)
  }
}

///|
/// Append multiple arguments to the command (or rightmost stage of a pipeline).
pub fn ChildProcess::args(
  self : ChildProcess,
  extra : ArrayView[String],
) -> ChildProcess {
  cp_map_standard(self, s => {
    let next = s.arguments.copy()
    for a in extra {
      next.push(a)
    }
    { ..s, arguments: next, }
  })
}

///|
/// Append a single argument to the command (or rightmost stage of a pipeline).
pub fn ChildProcess::arg(self : ChildProcess, value : String) -> ChildProcess {
  self.args([value][:])
}

///|
/// Set a single environment variable across the command (and every stage of a pipeline).
pub fn ChildProcess::env(
  self : ChildProcess,
  key : String,
  value : String,
) -> ChildProcess {
  cp_map_all(self, s => {
    let next = s.env.copy()
    next[key] = value
    { ..s, env: next, }
  })
}

///|
/// Set multiple environment variables across the command (and every stage of a pipeline)
/// and configure whether the parent environment is inherited (`extend_env`, default `true`).
pub fn ChildProcess::with_env(
  self : ChildProcess,
  vars : ArrayView[(String, String)],
  extend_env~ : Bool = true,
) -> ChildProcess {
  cp_map_all(self, s => {
    let next = s.env.copy()
    for pair in vars {
      next[pair.0] = pair.1
    }
    { ..s, env: next, extend_env, }
  })
}

///|
/// Set the working directory across the command (and every stage of a pipeline).
pub fn ChildProcess::cwd(self : ChildProcess, dir : String) -> ChildProcess {
  cp_map_all(self, s => { ..s, cwd: Some(dir), })
}

///|
/// Configure standard input routing for the command.
pub fn ChildProcess::stdin(
  self : ChildProcess,
  input : CommandInput,
) -> ChildProcess {
  match self {
    Standard(s) => Standard({ ..s, stdin: input, })
    Piped(left, right, opts) => Piped(left.stdin(input), right, opts)
  }
}

///|
/// Configure standard output routing for the command.
pub fn ChildProcess::stdout(
  self : ChildProcess,
  output : CommandOutput,
) -> ChildProcess {
  cp_map_standard(self, s => { ..s, stdout: output, })
}

///|
/// Configure standard error routing for the command.
pub fn ChildProcess::stderr(
  self : ChildProcess,
  output : CommandOutput,
) -> ChildProcess {
  cp_map_standard(self, s => { ..s, stderr: output, })
}

///|
/// Enable or disable running the command through the platform shell.
pub fn ChildProcess::shell(
  self : ChildProcess,
  enabled~ : Bool = true,
) -> ChildProcess {
  cp_map_standard(self, s => { ..s, shell: enabled, })
}

///|
/// Prepend a wrapper executable and arguments (e.g. `sudo`, `env`, `timeout`) in front of
/// a `Standard` command or the left-most stage of a pipeline (Effect `ChildProcess.prefix`).
pub fn ChildProcess::prefix(
  self : ChildProcess,
  program : String,
  args~ : ArrayView[String] = [],
) -> ChildProcess {
  match self {
    Standard(s) => {
      let next_args : Array[String] = args.to_owned()
      next_args.push(s.program)
      for a in s.arguments {
        next_args.push(a)
      }
      Standard({ ..s, program, arguments: next_args, })
    }
    Piped(left, right, opts) => Piped(left.prefix(program, args~), right, opts)
  }
}

///|
/// Pipe the output of `self` into the standard input of `next` (Effect
/// `ChildProcess.pipeTo`).
pub fn ChildProcess::pipe_to(
  self : ChildProcess,
  next : ChildProcess,
  from~ : PipeFrom = Stdout,
) -> ChildProcess {
  Piped(self, next, { from, })
}

///|
/// Whether this command is a single `Standard` invocation.
pub fn ChildProcess::is_standard(self : ChildProcess) -> Bool {
  self is Standard(_)
}

///|
/// Whether this command is a `Piped` pipeline.
pub fn ChildProcess::is_piped(self : ChildProcess) -> Bool {
  self is Piped(_, _, _)
}

///|
/// Parse an additional file-descriptor name such as `"fd3"` into its numeric index
/// (Effect `ChildProcess.parseFdName`). Rejects standard descriptors (`fd0`..`fd2`),
/// non-decimal suffixes, and malformed names by returning `None`.
pub fn ChildProcess::parse_fd_name(name : StringView) -> Int32? {
  if name.length() < 3 ||
    name.code_unit_at(0) != 102 ||
    name.code_unit_at(1) != 100 {
    return None
  }
  let mut acc = 0L
  for i = 2; i < name.length(); i = i + 1 {
    let cu = name.code_unit_at(i).to_int()
    if cu < 48 || cu > 57 {
      return None
    }
    acc = acc * 10L + (cu - 48).to_int64()
    if acc > 0x7fffffffL {
      return None
    }
  }
  if acc >= 3L {
    Some(acc.to_int())
  } else {
    None
  }
}

///|
/// Build a file-descriptor name such as `"fd3"` from its numeric index
/// (Effect `ChildProcess.fdName`).
pub fn ChildProcess::fd_name(fd : Int32) -> String {
  "fd\{fd}"
}

///|
/// Primitive operations backing a `ChildProcessHandle` (Effect
/// `ChildProcessSpawner.makeHandle`). `kill` must deliver exactly the given signal (and
/// nothing else) to a still-running process and may return before the process exits;
/// `ChildProcessHandle::kill` adds the wait-for-exit and the optional `SigKill`
/// escalation on top of it.
pub(all) struct ChildProcessHandleImpl {
  pid : Int32
  exit_code : async () -> Int32
  is_running : async () -> Bool
  kill : async (KillSignal) -> Unit
  stdin : () -> @Stream.Sink[Unit, Bytes, PlatformError]
  stdout : () -> @Stream.Stream[Bytes, PlatformError]
  stderr : () -> @Stream.Stream[Bytes, PlatformError]
  all : () -> @Stream.Stream[Bytes, PlatformError]
}

///|
/// Handle to a running child process (Effect `ChildProcessSpawner.ChildProcessHandle`).
pub struct ChildProcessHandle {
  priv ops : ChildProcessHandleImpl
}

///|
/// Construct a `ChildProcessHandle` from backend callbacks (Effect
/// `ChildProcessSpawner.makeHandle`).
pub fn ChildProcessHandle::make(
  ops : ChildProcessHandleImpl,
) -> ChildProcessHandle {
  { ops, }
}

///|
/// Operating system process identifier of the child process.
pub fn ChildProcessHandle::pid(self : ChildProcessHandle) -> Int32 {
  self.ops.pid
}

///|
/// Wait for the child process to exit and return its exit code (negative signal number if
/// terminated by signal).
pub async fn ChildProcessHandle::exit_code(
  self : ChildProcessHandle,
) -> @Concurrent.Outcome[Int32, PlatformError] noraise {
  pf_run("ChildProcess", "exit_code", None, () => {
    Success((self.ops.exit_code)())
  })
}

///|
/// Whether the child process has not yet exited.
pub async fn ChildProcessHandle::is_running(
  self : ChildProcessHandle,
) -> @Concurrent.Outcome[Bool, PlatformError] noraise {
  pf_run("ChildProcess", "is_running", None, () => {
    Success((self.ops.is_running)())
  })
}

///|
/// Send `signal` (default `SigTerm`) to the child process and wait for it to exit
/// (Effect `ChildProcessHandle.kill` with `KillOptions`). Exactly `signal` is sent:
/// without `force_kill_after` there is no escalation, so a child that ignores `signal`
/// keeps this call waiting until it exits or the caller is cancelled. With
/// `force_kill_after`, a child still running after that long is sent `SigKill`
/// (Effect `forceKillAfter`); an infinite duration means "never escalate". Killing a
/// process that already exited is a no-op.
pub async fn ChildProcessHandle::kill(
  self : ChildProcessHandle,
  signal~ : KillSignal = SigTerm,
  force_kill_after? : @Concurrent.Duration,
) -> @Concurrent.Outcome[Unit, PlatformError] noraise {
  pf_run("ChildProcess", "kill", None, () => {
    (self.ops.kill)(signal)
    let grace_ms : Int64? = match force_kill_after {
      Some(d) if signal != SigKill => d.to_millis()
      _ => None
    }
    match grace_ms {
      None => ignore((self.ops.exit_code)())
      Some(ms) => {
        let bounded = if ms < 0L {
          0
        } else if ms > 0x7fffffffL {
          0x7fffffff
        } else {
          ms.to_int()
        }
        let exited = @async.with_timeout_opt(bounded, () => {
          (self.ops.exit_code)()
        })
        if exited is None {
          (self.ops.kill)(SigKill)
          ignore((self.ops.exit_code)())
        }
      }
    }
    Success(())
  })
}

///|
/// Sink writing raw bytes to the child process's standard input.
pub fn ChildProcessHandle::stdin(
  self : ChildProcessHandle,
) -> @Stream.Sink[Unit, Bytes, PlatformError] {
  (self.ops.stdin)()
}

///|
/// Stream of raw byte chunks emitted on the child process's standard output.
pub fn ChildProcessHandle::stdout(
  self : ChildProcessHandle,
) -> @Stream.Stream[Bytes, PlatformError] {
  (self.ops.stdout)()
}

///|
/// Stream of raw byte chunks emitted on the child process's standard error.
pub fn ChildProcessHandle::stderr(
  self : ChildProcessHandle,
) -> @Stream.Stream[Bytes, PlatformError] {
  (self.ops.stderr)()
}

///|
/// Interleaved stream of standard output and standard error chunks.
pub fn ChildProcessHandle::all(
  self : ChildProcessHandle,
) -> @Stream.Stream[Bytes, PlatformError] {
  (self.ops.all)()
}

///|
/// Service boundary for spawning and collecting child processes (Effect
/// `ChildProcessSpawner`).
pub struct ChildProcessSpawner {
  priv spawn_fn : async (ChildProcess, @Async.AsyncScope) -> @Concurrent.Outcome[
    ChildProcessHandle,
    PlatformError,
  ]
}

///|
/// Construct a `ChildProcessSpawner` from a scoped `spawn` implementation (Effect
/// `ChildProcessSpawner.make`).
pub fn ChildProcessSpawner::make(
  spawn : async (ChildProcess, @Async.AsyncScope) -> @Concurrent.Outcome[
    ChildProcessHandle,
    PlatformError,
  ],
) -> ChildProcessSpawner {
  { spawn_fn: spawn, }
}

///|
/// Spawn `command` attached to `scope`; closing `scope` (including on cancellation)
/// terminates and cleans up the child process.
pub async fn ChildProcessSpawner::spawn(
  self : ChildProcessSpawner,
  command : ChildProcess,
  scope : @Async.AsyncScope,
) -> @Concurrent.Outcome[ChildProcessHandle, PlatformError] noraise {
  pf_run("ChildProcessSpawner", "spawn", None, () => {
    (self.spawn_fn)(command, scope)
  })
}

///|
/// Wait for `handle` to exit while reading and discarding `drain`, so a child blocked
/// on a full, unread output pipe can still finish (Effect `exitCode` races the exit code
/// against `runDrain(handle.all)`). Returns as soon as the process exits, even if a
/// descendant keeps the pipes open; a read failure before then is returned instead.
async fn cp_exit_code_draining(
  handle : ChildProcessHandle,
  drain : @Stream.Stream[Bytes, PlatformError],
) -> @Concurrent.Outcome[Int32, PlatformError] noraise {
  let tasks : Array[async () -> @Concurrent.Outcome[Int32, PlatformError]] = [
    () => handle.exit_code(),
    () => {
      match drain.run_drain() {
        Success(_) => handle.exit_code()
        other => other.map(_ => 0)
      }
    },
  ]
  @Async.race_first(tasks[:])
}

///|
/// Spawn `command` in a fresh scope, wait for completion, and return its exit code.
/// Piped `stdout` and `stderr` are read and discarded while waiting, so a chatty child
/// cannot block on a full pipe (Effect `ChildProcessSpawner.exitCode`).
pub async fn ChildProcessSpawner::exit_code(
  self : ChildProcessSpawner,
  command : ChildProcess,
) -> @Concurrent.Outcome[Int32, PlatformError] noraise {
  let (out, _cleanup) = @Async.with_async_scope(Sequential, 5000, scope => {
    match self.spawn(command, scope) {
      Success(handle) => cp_exit_code_draining(handle, handle.all())
      other => other.map(_ => 0)
    }
  })
  out
}

///|
/// Stream the UTF-8 decoded output of `command` as string chunks (optionally interleaving
/// `stderr` when `include_stderr` is `true`). Without `include_stderr`, piped `stderr`
/// is read and discarded until `stdout` ends so the child cannot block on it (Effect
/// `Stream.drainFork(handle.stdout, handle.stderr)`).
pub fn ChildProcessSpawner::stream_string(
  self : ChildProcessSpawner,
  command : ChildProcess,
  include_stderr~ : Bool = false,
) -> @Stream.Stream[String, PlatformError] {
  @Stream.Stream::unwrap_scoped(scope => {
    match self.spawn(command, scope) {
      Success(handle) => {
        let bytes_stream = if include_stderr {
          handle.all()
        } else {
          handle.stdout().merge_left(handle.stderr())
        }
        Success(
          bytes_stream.decode_utf8(on_invalid=msg => {
            PlatformError::system_error(
              InvalidData,
              module_name="ChildProcessSpawner",
              method_name="stream_string",
              description=msg,
            )
          }),
        )
      }
      other => other.map(_ => @Stream.Stream::empty())
    }
  })
}

///|
/// Stream the output of `command` split into lines.
pub fn ChildProcessSpawner::stream_lines(
  self : ChildProcessSpawner,
  command : ChildProcess,
  include_stderr~ : Bool = false,
) -> @Stream.Stream[String, PlatformError] {
  self.stream_string(command, include_stderr~).split_lines()
}

///|
/// Run `command` to completion and collect its output as a single `Bytes` value
/// (optionally interleaving `stderr` when `include_stderr` is `true`). Without
/// `include_stderr`, piped `stderr` is read and discarded until the process exits.
pub async fn ChildProcessSpawner::bytes(
  self : ChildProcessSpawner,
  command : ChildProcess,
  include_stderr~ : Bool = false,
) -> @Concurrent.Outcome[Bytes, PlatformError] noraise {
  let (out, _cleanup) = @Async.with_async_scope(Sequential, 5000, scope => {
    let handle = match self.spawn(command, scope) {
      Success(h) => h
      other => return other.map(_ => b"")
    }
    let bytes_stream = if include_stderr {
      handle.all()
    } else {
      handle.stdout().merge_left(handle.stderr())
    }
    let chunks = match bytes_stream.run_collect() {
      Success(cs) => cs
      other => return other.map(_ => b"")
    }
    let rest : @Stream.Stream[Bytes, PlatformError] = if include_stderr {
      @Stream.Stream::empty()
    } else {
      handle.stderr()
    }
    match cp_exit_code_draining(handle, rest) {
      Success(_) => ()
      other => return other.map(_ => b"")
    }
    let all_bytes : Array[Byte] = []
    for c in chunks {
      for b in c {
        all_bytes.push(b)
      }
    }
    Success(Bytes::from_array(all_bytes))
  })
  out
}

///|
/// Run `command` to completion and collect its UTF-8 output as a single string.
pub async fn ChildProcessSpawner::string(
  self : ChildProcessSpawner,
  command : ChildProcess,
  include_stderr~ : Bool = false,
) -> @Concurrent.Outcome[String, PlatformError] noraise {
  match self.bytes(command, include_stderr~) {
    Success(raw_bytes) =>
      Success(@utf8.decode(raw_bytes)) catch {
        _ =>
          Failure(
            PlatformError::system_error(
              InvalidData,
              module_name="ChildProcessSpawner",
              method_name="string",
              description="child process output is not valid UTF-8",
            ),
          )
      }
    other => other.map(_ => "")
  }
}

///|
/// Run `command` to completion and collect its output split into lines.
pub async fn ChildProcessSpawner::lines(
  self : ChildProcessSpawner,
  command : ChildProcess,
  include_stderr~ : Bool = false,
) -> @Concurrent.Outcome[Array[String], PlatformError] noraise {
  self.stream_lines(command, include_stderr~).run_collect()
}

///|
/// Canned process output returned by a `ChildProcessSpawner::mock` handler.
#derive(Eq, @debug.Debug)
pub(all) struct MockProcessOutput {
  exit_code : Int32
  stdout : Bytes
  stderr : Bytes
  pid : Int32
}

///|
/// Construct a `MockProcessOutput` from UTF-8 `stdout` / `stderr` strings.
pub fn MockProcessOutput::text(
  stdout~ : String = "",
  stderr~ : String = "",
  exit_code~ : Int32 = 0,
  pid~ : Int32 = 1,
) -> MockProcessOutput {
  {
    exit_code,
    stdout: @utf8.encode(stdout[:]),
    stderr: @utf8.encode(stderr[:]),
    pid,
  }
}

///|
/// The exit code reported for a process terminated by `sig` (the negated POSIX signal
/// number, as `ChildProcessHandle::exit_code` reports for live processes).
fn cp_signal_exit_code(sig : KillSignal) -> Int32 {
  match sig {
    SigHup => -1
    SigInt => -2
    SigKill => -9
    SigTerm => -15
  }
}

///|
/// Create a deterministic in-memory `ChildProcessSpawner` for unit tests across all
/// targets.
pub fn ChildProcessSpawner::mock(
  handler : async (ChildProcess) -> @Concurrent.Outcome[
    MockProcessOutput,
    PlatformError,
  ],
) -> ChildProcessSpawner {
  ChildProcessSpawner::make((cmd, _scope) => {
    match handler(cmd) {
      Success(out) => {
        let killed : Ref[KillSignal?] = Ref(None)
        let stdout_stream = if out.stdout.is_empty() {
          @Stream.Stream::empty()
        } else {
          @Stream.Stream::succeed(out.stdout)
        }
        let stderr_stream = if out.stderr.is_empty() {
          @Stream.Stream::empty()
        } else {
          @Stream.Stream::succeed(out.stderr)
        }
        let all_chunks : Array[Bytes] = []
        if !out.stdout.is_empty() {
          all_chunks.push(out.stdout)
        }
        if !out.stderr.is_empty() {
          all_chunks.push(out.stderr)
        }
        Success(
          ChildProcessHandle::make({
            pid: out.pid,
            exit_code: () => {
              match killed.val {
                Some(sig) => cp_signal_exit_code(sig)
                None => out.exit_code
              }
            },
            is_running: () => false,
            kill: sig => if killed.val is None { killed.val = Some(sig) },
            stdin: () => @Stream.Sink::drain(),
            stdout: () => stdout_stream,
            stderr: () => stderr_stream,
            all: () => @Stream.Stream::from_view(all_chunks[:]),
          }),
        )
      }
      other => other.map(_ => abort("unreachable"))
    }
  })
}

///|
let child_process_spawner_tag : @Layer.ServiceTag[ChildProcessSpawner] = @Layer.ServiceTag::new(
  "Platform.ChildProcessSpawner",
)

///|
/// The `@Layer.ServiceTag` under which `ChildProcessSpawner` is registered in a
/// `@Layer.Context`.
pub fn ChildProcessSpawner::tag() -> @Layer.ServiceTag[ChildProcessSpawner] {
  child_process_spawner_tag
}

///|
/// A layer providing this `ChildProcessSpawner` under `ChildProcessSpawner::tag()`.
pub fn[E] ChildProcessSpawner::layer(
  self : ChildProcessSpawner,
) -> @Layer.Layer[E] {
  @Layer.Layer::succeed(child_process_spawner_tag, self)
}
