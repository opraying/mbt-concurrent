/// - **Overlay**: raii-async — Live `ChildProcessSpawner` backend wrapping `moonbitlang/core/async/process` on `native` and `wasm` with OS piping and cancellation-safe process termination.

///|
/// `moonbitlang/core/async/signal` has no `SIGKILL`; `kill(SigKill)` goes through
/// `@process.hard_cancel` instead, so the `SigKill` arm here is only a fallback.
fn live_kill_signal(sig : KillSignal) -> @signal.Signal {
  match sig {
    SigTerm => SIGTERM
    SigKill => SIGTERM
    SigInt => SIGINT
    SigHup => SIGHUP
  }
}

///|
/// Direct `kill(2)` on native. RC sealed `CancellationHandler` (its inner
/// function is no longer reachable from other packages), so the previous
/// `(@process.graceful_cancel(...).0)(pid)` / `hard_cancel().0` invocations
/// no longer compile; signal delivery to orphan processes goes through libc
/// `kill` instead, preserving the exact-signal semantics.
#cfg(target="native")
extern "C" fn live_libc_kill(pid : Int32, sig : Int32) -> Int32 = "kill"

///|
#cfg(target="native")
fn live_kill_pid(pid : Int32, signal : @signal.Signal) -> Unit {
  ignore(live_libc_kill(pid, signal.to_int()))
}

///|
#cfg(all(target="native", not(platform="windows")))
fn live_kill_hard(pid : Int32) -> Unit {
  ignore(live_libc_kill(pid, 9)) // SIGKILL
}

///|
#cfg(all(target="native", platform="windows"))
fn live_kill_hard(pid : Int32) -> Unit {
  // Windows has no SIGKILL; SIGTERM is the closest supported signal.
  ignore(live_libc_kill(pid, 15))
}

///|
#cfg(target="wasm")
fn live_kill_pid(pid : Int32, signal : @signal.Signal) -> Unit {
  // RC core exposes no signal delivery for orphan processes on wasm;
  // callers close the process handles instead.
  ignore(pid)
  ignore(signal)
}

///|
#cfg(target="wasm")
fn live_kill_hard(pid : Int32) -> Unit {
  ignore(pid)
}

///|
/// Deliver exactly `signal` to `pid`.
fn live_send_signal(pid : Int32, signal : @signal.Signal) -> Unit {
  live_kill_pid(pid, signal)
}

///|
fn live_stdin_mode(input : CommandInput) -> @process.ProcessInput {
  match input {
    Pipe | FromBytes(_) | FromString(_) => FeedFromParent
    Inherit => Inherit
    Ignore => Empty
    FromFile(p) => FromFile(p[:])
  }
}

///|
fn live_stdout_mode(output : CommandOutput) -> @process.ProcessOutput {
  match output {
    Pipe => Collect
    Inherit => Inherit
    Ignore => Discard
    ToFile(p) => ToFile(p[:])
    AppendFile(p) => AppendFile(p[:])
  }
}

///|
/// Reads go through `gate`, so closing it (the handle's scope closed, or the child
/// killed and reaped) ends a pending read with end of stream even when a grandchild
/// still holds the pipe open; core/async does not wake a read when its pipe is
/// closed (docs/UPSTREAM_ISSUES.md#u1).
fn live_read_stream(
  reader : @process.ReadFromProcess,
  method_name : String,
  gate : @Async.CloseGate,
) -> @Stream.Stream[Bytes, PlatformError] {
  @Stream.Stream::from_pull((_scope, _group) => {
    @Stream.Pull::new(() => {
      match
        (@async.handle_cancellation(() => gate.race(() => reader.read())) catch {
          err =>
            return Halt(
              @Concurrent.Cause::fail(
                PlatformError::from_error(
                  err,
                  module_name="ChildProcess",
                  method_name~,
                ),
              ),
            )
        }) {
        Some(Some(Some(bytes))) => Emit([bytes])
        Some(Some(None)) | Some(None) => End
        None =>
          Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("ChildProcess.\{method_name} cancelled"),
            ),
          )
      }
    })
  })
}

///|
priv struct StdinFeeder {
  started : Ref[Bool]
  feed : async () -> Unit
}

///|
fn live_start_feeders(
  group : @async.TaskGroup,
  feeders : Array[StdinFeeder],
) -> Unit {
  for feeder in feeders {
    if !feeder.started.val {
      feeder.started.val = true
      group.spawn_bg(no_wait=true, allow_failure=true, feeder.feed)
    }
  }
}

///|
fn live_attach_feeders(
  stream : @Stream.Stream[Bytes, PlatformError],
  feeders : Array[StdinFeeder],
) -> @Stream.Stream[Bytes, PlatformError] {
  if feeders.is_empty() {
    return stream
  }
  @Stream.Stream::from_pull((scope, group) => {
    live_start_feeders(group, feeders)
    stream.to_pull(scope, group)
  })
}

///|
fn live_write_sink(
  writer : @process.WriteToProcess,
  close_stdin : () -> Unit,
  gate : @Async.CloseGate,
) -> @Stream.Sink[Unit, Bytes, PlatformError] {
  @Stream.Sink::new((pull, _scope) => {
    defer close_stdin()
    while true {
      match pull.next() {
        Emit(chunk) =>
          for bytes in chunk {
            match
              pf_run("ChildProcess", "stdin", None, () => {
                // a write blocked on a full pipe is woken when stdin is closed
                if gate.race(() => writer.write(bytes[:])) is None {
                  return Failure(
                    PlatformError::system_error(
                      BadResource,
                      module_name="ChildProcess",
                      method_name="stdin",
                      description="the child process's standard input was closed",
                    ),
                  )
                }
                Success(())
              }) {
              Success(_) => ()
              other => return other
            }
          }
        End => break
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
    Success(())
  })
}

///|
fn live_resolve_shell_for(
  spec : StandardCommand,
  windows~ : Bool,
) -> (String, Array[String]) raise PlatformError {
  if !spec.shell {
    return (spec.program, spec.arguments)
  }
  let all_words : Array[String] = [spec.program]
  for a in spec.arguments {
    all_words.push(a)
  }
  if windows {
    let quoted : Array[String] = []
    for w in all_words {
      let q = CommandLine::quote_cmd(w[:]) catch {
        CommandLineError(message~, ..) =>
          raise PlatformError::bad_argument(
            module_name="ChildProcess",
            method_name="spawn",
            description=message,
          )
      }
      quoted.push(q)
    }
    ("cmd.exe", ["/C", quoted.join(" ")])
  } else {
    let joined = CommandLine::join(all_words[:], format=Posix) catch {
      CommandLineError(message~, ..) =>
        raise PlatformError::bad_argument(
          module_name="ChildProcess",
          method_name="spawn",
          description=message,
        )
    }
    ("/bin/sh", ["-c", joined])
  }
}

///|
fn live_resolve_shell(
  spec : StandardCommand,
) -> (String, Array[String]) raise PlatformError {
  live_resolve_shell_for(spec, windows=@async.platform is Windows)
}

///|
async fn live_spawn_standard(
  spec : StandardCommand,
  scope : @Async.AsyncScope,
  override_stdin : @process.ProcessInput?,
  override_stdout : @process.ProcessOutput?,
  override_stderr : @process.ProcessOutput?,
) -> (ChildProcessHandle, Array[StdinFeeder]) {
  let (prog, args) = live_resolve_shell(spec)
  let stdin_cfg = override_stdin.unwrap_or(live_stdin_mode(spec.stdin))
  let stdout_cfg = override_stdout.unwrap_or(live_stdout_mode(spec.stdout))
  let stderr_cfg = override_stderr.unwrap_or(live_stdout_mode(spec.stderr))
  let proc = match spec.cwd {
    Some(dir) =>
      @process.spawn_orphan(
        prog[:],
        args[:],
        extra_env=spec.env,
        inherit_env=spec.extend_env,
        stdin=stdin_cfg,
        stdout=stdout_cfg,
        stderr=stderr_cfg,
        cwd=dir[:],
      )
    None =>
      @process.spawn_orphan(
        prog[:],
        args[:],
        extra_env=spec.env,
        inherit_env=spec.extend_env,
        stdin=stdin_cfg,
        stdout=stdout_cfg,
        stderr=stderr_cfg,
      )
  }
  // Writes to stdin and reads from stdout/stderr run through close gates: closing a
  // gate wakes the pending call, and the pipe itself is closed (the gate's release)
  // only once no call is in flight.
  let stdin_closed = Ref(false)
  let in_gate = @Async.CloseGate::new(release=() => {
    if !stdin_closed.val {
      stdin_closed.val = true
      proc.stdin.close()
    }
  })
  let close_stdin = () => in_gate.close()
  let out_gate = @Async.CloseGate::new(release=() => {
    proc.stdout.close()
    proc.stderr.close()
  })
  // set by `kill`: once the child is reaped, pending reads and writes are woken
  // even if a grandchild still holds a pipe open
  let kill_requested = Ref(false)
  let close_gates = () => {
    in_gate.close()
    out_gate.close()
  }
  // Prepare lazy concurrent stdin feeder for inline bytes/string payloads so large
  // (>64 KiB) payloads never deadlock against unread child stdout pipes.
  let feeders : Array[StdinFeeder] = []
  if override_stdin is None {
    let inline_payload : Bytes? = match spec.stdin {
      FromBytes(b) => Some(b)
      FromString(s) => Some(@utf8.encode(s[:]))
      _ => None
    }
    match inline_payload {
      Some(payload) =>
        if payload.is_empty() {
          close_stdin()
        } else {
          feeders.push({
            started: Ref(false),
            feed: () => {
              defer close_stdin()
              ignore(
                in_gate.race(() => proc.stdin.write(payload[:])) catch {
                  _ => None
                },
              )
            },
          })
        }
      None => ()
    }
  }
  let wait_mu = @async.Mutex::Mutex()
  let exit_cache : Ref[Int32?] = { val: None, }
  let handles_closed = Ref(false)
  let wait_for_exit : async () -> Int32 = () => {
    wait_mu.acquire()
    defer wait_mu.release()
    match exit_cache.val {
      Some(code) => code
      None => {
        let mut code = 0
        if feeders.is_empty() || feeders[0].started.val {
          code = proc.wait()
        } else {
          @async.with_task_group(group => {
            live_start_feeders(group, feeders)
            code = proc.wait()
          })
        }
        exit_cache.val = Some(code)
        if kill_requested.val {
          close_gates()
        }
        code
      }
    }
  }
  let close_handles = () => {
    if !handles_closed.val {
      handles_closed.val = true
      close_gates()
      proc.close()
    }
  }
  let fin_result = scope.add_finalizer("ChildProcess.kill", _ => {
    @async.protect_from_cancel(() => {
      if exit_cache.val is None {
        live_kill_hard(proc.pid)
        ignore(wait_for_exit() catch { _ => -9 })
      }
      close_handles()
    })
    Ok(())
  })
  if fin_result is Err(msg) {
    @async.protect_from_cancel(() => {
      live_kill_hard(proc.pid)
      ignore(wait_for_exit() catch { _ => -9 })
      close_handles()
    })
    raise PlatformError::system_error(
      BadResource,
      module_name="ChildProcess",
      method_name="spawn",
      description="cannot attach child process to closed scope: \{msg}",
    )
  }
  let has_stdout_pipe = override_stdout is None && spec.stdout is Pipe
  let has_stderr_pipe = override_stderr is None && spec.stderr is Pipe
  let stdout_stream = () => {
    if has_stdout_pipe {
      live_attach_feeders(
        live_read_stream(proc.stdout, "stdout", out_gate),
        feeders,
      )
    } else {
      @Stream.Stream::empty()
    }
  }
  let stderr_stream = () => {
    if has_stderr_pipe {
      live_attach_feeders(
        live_read_stream(proc.stderr, "stderr", out_gate),
        feeders,
      )
    } else {
      @Stream.Stream::empty()
    }
  }
  let all_stream = () => {
    if has_stdout_pipe && has_stderr_pipe {
      stdout_stream().merge(stderr_stream())
    } else if has_stdout_pipe {
      stdout_stream()
    } else if has_stderr_pipe {
      stderr_stream()
    } else {
      @Stream.Stream::empty()
    }
  }
  let handle = ChildProcessHandle::make({
    pid: proc.pid,
    exit_code: () => wait_for_exit(),
    is_running: () => {
      // A child that exited without being waited for must not report running
      // forever: reap it with a short bounded wait. The probe skips the stdin
      // feeders (cancelling one would truncate its payload) and defers to an
      // in-flight `exit_code` waiter, which fills the cache itself.
      if exit_cache.val is None && wait_mu.try_acquire() {
        defer wait_mu.release()
        if exit_cache.val is None {
          let probed = @async.with_timeout_opt(2, () => proc.wait()) catch {
            _ => None
          }
          if probed is Some(code) {
            exit_cache.val = Some(code)
          }
        }
      }
      exit_cache.val is None
    },
    kill: sig => {
      kill_requested.val = true
      if exit_cache.val is Some(_) {
        close_gates()
        return ()
      }
      match sig {
        SigKill => live_kill_hard(proc.pid)
        _ => live_send_signal(proc.pid, live_kill_signal(sig))
      }
    },
    stdin: () => live_write_sink(proc.stdin, close_stdin, in_gate),
    stdout: stdout_stream,
    stderr: stderr_stream,
    all: all_stream,
  })
  (handle, feeders)
}

///|
async fn live_spawn_command(
  cmd : ChildProcess,
  scope : @Async.AsyncScope,
  override_stdin : @process.ProcessInput?,
  override_stdout : @process.ProcessOutput?,
  override_stderr : @process.ProcessOutput?,
) -> (ChildProcessHandle, Array[StdinFeeder]) {
  match cmd {
    Standard(spec) =>
      live_spawn_standard(
        spec, scope, override_stdin, override_stdout, override_stderr,
      )
    Piped(left, right, opts) => {
      let (pipe_in, pipe_out) = @process.pipe_between_process()
      defer pipe_in.close()
      defer pipe_out.close()
      let (left_out, left_err) : (
        @process.ProcessOutput?,
        @process.ProcessOutput?,
      ) = match opts.from {
        Stdout => (Some(Shared(pipe_out)), None)
        Stderr => (None, Some(Shared(pipe_out)))
        All => (Some(Shared(pipe_out)), Some(DuplicateStdout))
      }
      let (left_handle, left_feeders) = live_spawn_command(
        left, scope, override_stdin, left_out, left_err,
      )
      let (right_handle, right_feeders) = live_spawn_command(
        right,
        scope,
        Some(Shared(pipe_in)),
        override_stdout,
        override_stderr,
      )
      let combined_feeders : Array[StdinFeeder] = []
      for f in left_feeders {
        combined_feeders.push(f)
      }
      for f in right_feeders {
        combined_feeders.push(f)
      }
      // Return a handle focused on the downstream process while ensuring upstream exits cleanly.
      let handle = ChildProcessHandle::make({
        pid: right_handle.pid(),
        exit_code: () => {
          let mut code = 0
          if combined_feeders.is_empty() {
            code = (right_handle.ops.exit_code)()
            ignore((left_handle.ops.exit_code)() catch { _ => 0 })
          } else {
            @async.with_task_group(group => {
              live_start_feeders(group, combined_feeders)
              code = (right_handle.ops.exit_code)()
              ignore((left_handle.ops.exit_code)() catch { _ => 0 })
            })
          }
          code
        },
        is_running: () => (right_handle.ops.is_running)(),
        kill: sig => {
          (left_handle.ops.kill)(sig) catch {
            _ => ()
          }
          (right_handle.ops.kill)(sig)
        },
        stdin: () => left_handle.stdin(),
        stdout: () => {
          live_attach_feeders(right_handle.stdout(), combined_feeders)
        },
        stderr: () => {
          live_attach_feeders(right_handle.stderr(), combined_feeders)
        },
        all: () => live_attach_feeders(right_handle.all(), combined_feeders),
      })
      (handle, combined_feeders)
    }
  }
}

///|
/// Live `ChildProcessSpawner` backed by `moonbitlang/core/async/process` on `native` and
/// `wasm` (on `js`, spawning fails with `PlatformError` `Unsupported`).
pub fn ChildProcessSpawner::live() -> ChildProcessSpawner {
  ChildProcessSpawner::make((cmd, scope) => {
    pf_run("ChildProcessSpawner", "spawn", None, () => {
      let (handle, _) = live_spawn_command(cmd, scope, None, None, None)
      Success(handle)
    })
  })
}

///|
/// A layer providing `ChildProcessSpawner::live()` under `ChildProcessSpawner::tag()`.
pub fn[E] ChildProcessSpawner::layer_live() -> @Layer.Layer[E] {
  ChildProcessSpawner::live().layer()
}
