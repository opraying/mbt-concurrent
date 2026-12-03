///|
fn[A] cpl_val(
  out : @Concurrent.Outcome[A, @Platform.PlatformError],
  what : String,
) -> A raise {
  match out {
    Success(v) => v
    other => fail("\{what}: \{other.map(_ => ())}")
  }
}

///|
fn cpl_sh(script : String) -> @Platform.ChildProcess {
  @Platform.ChildProcess::make("/bin/sh", args=["-c", script][:])
}

///|
/// Whether `pid` still exists. `kill -0` also succeeds for an unreaped zombie, so
/// `false` means the child was both killed and reaped.
async fn cpl_pid_alive(pid : Int32) -> Bool {
  let probe = @Platform.ChildProcessSpawner::live().exit_code(
    @Platform.ChildProcess::make(
      "/bin/kill",
      args=["-0", pid.to_string()][:],
      stderr=Ignore,
    ),
  )
  cpl_val(probe, "kill -0 probe") == 0
}

///|
fn cpl_parse_pid(text : String) -> Int32 raise {
  let mut n = 0
  let mut any = false
  for ch in text.trim() {
    guard ch >= '0' && ch <= '9' else { fail("bad pid file content: \{text}") }
    n = n * 10 + (ch.to_int() - '0'.to_int())
    any = true
  }
  guard any else { fail("empty pid file") }
  n
}

///|
/// Poll `path` (bounded) until it holds a pid written by a child shell.
async fn cpl_wait_pid_file(fs : @Platform.FileSystem, path : String) -> Int32 {
  for _ in 0..<500 {
    if fs.read_file_string(path) is Success(text) && text.trim().length() > 0 {
      return cpl_parse_pid(text)
    }
    @async.sleep(10)
  }
  fail("pid file \{path} never appeared")
}

///|
async test "ChildProcess live: exit codes, signal exits, and cached exit_code" {
  let spawner = @Platform.ChildProcessSpawner::live()
  for code in [0, 1, 3, 42, 255] {
    assert_eq(
      cpl_val(spawner.exit_code(cpl_sh("exit \{code}")), "exit \{code}"),
      code,
    )
  }
  // A child killed by a signal reports the negated signal number
  assert_eq(
    cpl_val(spawner.exit_code(cpl_sh("kill -9 $$")), "SIGKILL self"),
    -9,
  )
  assert_eq(
    cpl_val(spawner.exit_code(cpl_sh("kill -TERM $$")), "SIGTERM self"),
    -15,
  )
  // exit_code can be awaited repeatedly; kill after exit is a harmless no-op
  let (out, _) = @Async.with_async_scope(Sequential, 3000, scope => {
    let h = match spawner.spawn(cpl_sh("exit 7"), scope) {
      Success(h) => h
      other => return other.map(_ => (0, 0, false))
    }
    let a = h.exit_code()
    let b = h.exit_code()
    let killed = h.kill()
    let running = h.is_running()
    match (a, b, killed, running) {
      (Success(x), Success(y), Success(_), Success(r)) => Success((x, y, r))
      _ => Success((-1, -1, true))
    }
  })
  assert_eq(cpl_val(out, "exit 7 twice"), (7, 7, false))
}

///|
async test "ChildProcess live: kill delivers SigTerm, SigInt, SigHup and SigKill" {
  let spawner = @Platform.ChildProcessSpawner::live()
  let cases : Array[(@Platform.KillSignal, Int32)] = [
    (SigTerm, -15),
    (SigInt, -2),
    (SigHup, -1),
    (SigKill, -9),
  ]
  for case in cases {
    let (sig, expected) = case
    let (out, _) = @Async.with_async_scope(Sequential, 3000, scope => {
      let h = match
        spawner.spawn(
          @Platform.ChildProcess::make("/bin/sleep", args=["30"][:]),
          scope,
        ) {
        Success(h) => h
        other => return other.map(_ => (0, true))
      }
      match h.kill(signal=sig) {
        Success(_) => ()
        other => return other.map(_ => (0, true))
      }
      match (h.exit_code(), h.is_running()) {
        (Success(code), Success(running)) => Success((code, running))
        _ => Success((0, true))
      }
    })
    assert_eq(cpl_val(out, "kill \{@debug.to_string(sig)}"), (expected, false))
  }
}

///|
async test "ChildProcess live: env, extend_env=false, cwd, shell quoting, and spawn errors" {
  let spawner = @Platform.ChildProcessSpawner::live()
  let fs = @Platform.FileSystem::live()
  let tmp = cpl_val(fs.make_temp_directory(prefix="mbt-cp-env"), "temp dir")
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp, recursive=true, force=true))
  })
  let real_tmp = cpl_val(fs.real_path(tmp), "real_path")
  // env adds to the inherited environment; extend_env=false starts from scratch
  let probe = cpl_sh("printf '%s|%s' \"$MBT_CP_A\" \"${HOME:-unset}\"")
  let inherited = cpl_val(
    spawner.string(probe.env("MBT_CP_A", "a b'c")),
    "env inherited",
  )
  assert_true(inherited.has_prefix("a b'c|"))
  assert_true(!inherited.has_suffix("|unset"))
  assert_eq(
    cpl_val(
      spawner.string(
        probe.with_env([("MBT_CP_A", "only")][:], extend_env=false),
      ),
      "env isolated",
    ),
    "only|unset",
  )
  // cwd
  assert_eq(
    cpl_val(
      spawner.string(@Platform.ChildProcess::make("/bin/pwd").cwd(real_tmp)),
      "pwd",
    ),
    real_tmp + "\n",
  )
  // shell=true quotes every word so spaces, quotes and metacharacters stay literal
  let shell_cmd = @Platform.ChildProcess::make(
    "printf",
    args=["%s|", "a b", "it's", "$HOME", "x;y", "*"][:],
    shell=true,
  )
  assert_eq(
    cpl_val(spawner.string(shell_cmd), "shell quoting"),
    "a b|it's|$HOME|x;y|*|",
  )
  // Spawn errors surface as failures, never as hangs
  let missing_cwd = spawner.exit_code(
    @Platform.ChildProcess::make("/bin/pwd").cwd(real_tmp + "/does-not-exist"),
  )
  assert_true(missing_cwd is Failure(_))
  let missing_prog = spawner.exit_code(
    @Platform.ChildProcess::make(real_tmp + "/no-such-program"),
  )
  match missing_prog {
    Failure(err) => assert_true(err.is_not_found())
    Success(code) => assert_eq(code, 127)
    other => fail("missing program: \{other}")
  }
}

///|
async test "ChildProcess live: 1 MiB on stdout and stderr at once never deadlocks" {
  let spawner = @Platform.ChildProcessSpawner::live()
  let mib = 1048576
  let both = cpl_sh(
    "head -c \{mib} /dev/zero; head -c \{mib} /dev/zero >&2; echo tail",
  )
  let bounded = (
    f : async () -> @Concurrent.Outcome[Int32, @Platform.PlatformError],
  ) => @Async.timeout(@Concurrent.Duration::millis(60000L), f)
  // stdout only: stderr must be drained in the background (Effect drainFork)
  let stdout_only = bounded(() => spawner.bytes(both).map(b => b.length()))
  assert_eq(cpl_val(stdout_only, "bytes stdout only"), mib + 5)
  let interleaved = bounded(() => {
    spawner.bytes(both, include_stderr=true).map(b => b.length())
  })
  assert_eq(cpl_val(interleaved, "bytes include_stderr"), 2 * mib + 5)
  // string() and lines() share the draining behaviour
  let str_len = bounded(() => spawner.string(both).map(s => s.length()))
  assert_eq(cpl_val(str_len, "string stdout only"), mib + 5)
  let lines = bounded(() => spawner.lines(both).map(ls => ls.length()))
  assert_eq(cpl_val(lines, "lines stdout only"), 1)
  // exit_code() drains everything it does not return
  let code = bounded(() => {
    spawner.exit_code(
      cpl_sh("head -c \{mib} /dev/zero; head -c \{mib} /dev/zero >&2; exit 4"),
    )
  })
  assert_eq(cpl_val(code, "exit_code with unread output"), 4)
  // Reading both handle streams concurrently sees every byte of each
  let (counted, _) = @Async.with_async_scope(Sequential, 3000, scope => {
    let h = match spawner.spawn(both, scope) {
      Success(h) => h
      other => return other.map(_ => (0, 0))
    }
    let out_n = Ref(0)
    let err_n = Ref(0)
    let merged = h.stdout().merge_result(h.stderr())
    match
      merged.run_for_each(item => {
        match item {
          Ok(b) => out_n.val += b.length()
          Err(b) => err_n.val += b.length()
        }
        Success(())
      }) {
      Success(_) => ()
      other => return other.map(_ => (0, 0))
    }
    ignore(h.exit_code())
    Success((out_n.val, err_n.val))
  })
  assert_eq(cpl_val(counted, "concurrent stdout/stderr"), (mib + 5, mib))
}

///|
async test "ChildProcess live: stdin sink, pipelines, and pipeline exit codes" {
  let spawner = @Platform.ChildProcessSpawner::live()
  // Write through the stdin sink; finishing the sink closes stdin so cat exits
  let (echoed, _) = @Async.with_async_scope(Sequential, 3000, scope => {
    let h = match
      spawner.spawn(@Platform.ChildProcess::make("/bin/cat"), scope) {
      Success(h) => h
      other => return other.map(_ => "")
    }
    let chunks : Array[Bytes] = [b"alpha\n", b"beta\n"]
    match @Stream.Stream::from_view(chunks[:]).run(h.stdin()) {
      Success(_) => ()
      other => return other.map(_ => "")
    }
    match h.stdout().run_collect() {
      Success(cs) => {
        let sb = StringBuilder()
        for c in cs {
          sb.write_string(@utf8.decode_lossy(c[:]))
        }
        Success(sb.to_string())
      }
      other => other.map(_ => "")
    }
  })
  assert_eq(cpl_val(echoed, "cat via stdin sink"), "alpha\nbeta\n")
  // A pipeline reports the exit code of its last stage
  assert_eq(
    cpl_val(
      spawner.exit_code(cpl_sh("exit 3").pipe_to(cpl_sh("cat >/dev/null"))),
      "left fails",
    ),
    0,
  )
  assert_eq(
    cpl_val(
      spawner.exit_code(cpl_sh("echo x").pipe_to(cpl_sh("exit 5"))),
      "right fails",
    ),
    5,
  )
  // Three stages, stderr piping, and lines without a trailing newline
  let three = cpl_sh("printf 'b\\na\\nc'")
    .pipe_to(@Platform.ChildProcess::make("/usr/bin/sort"))
    .pipe_to(
      @Platform.ChildProcess::make("/usr/bin/tr", args=["a-z", "A-Z"][:]),
    )
  assert_eq(cpl_val(spawner.lines(three), "three stages"), ["A", "B", "C"])
  let from_err = cpl_sh("echo out; echo err >&2").pipe_to(
    @Platform.ChildProcess::make("/bin/cat"),
    from=Stderr,
  )
  assert_eq(cpl_val(spawner.string(from_err), "pipe from stderr"), "err\n")
}

///|
async test "ChildProcess live: cancelling a pipeline kills and reaps every stage" {
  let spawner = @Platform.ChildProcessSpawner::live()
  let fs = @Platform.FileSystem::live()
  let tmp = cpl_val(fs.make_temp_directory(prefix="mbt-cp-cancel"), "temp dir")
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp, recursive=true, force=true))
  })
  let left_pid_file = tmp + "/left.pid"
  let right_pid_file = tmp + "/right.pid"
  let pipeline = cpl_sh("echo $$ > '\{left_pid_file}'; exec /bin/sleep 30").pipe_to(
    cpl_sh("echo $$ > '\{right_pid_file}'; exec /bin/sleep 30"),
  )
  let pids = Ref((0, 0))
  let t0 = @async.now()
  let (out, _) = @Async.with_async_scope(Sequential, 5000, scope => {
    let h = match spawner.spawn(pipeline, scope) {
      Success(h) => h
      other => return other.map(_ => 0)
    }
    // Race the blocking exit_code against "both pids known": the loser (exit_code)
    // is cancelled, then closing the scope must kill and reap both stages.
    let tasks : Array[
      async () -> @Concurrent.Outcome[Int32, @Platform.PlatformError],
    ] = [
      () => h.exit_code(),
      () => {
        let left = cpl_wait_pid_file(fs, left_pid_file) catch {
          _ => return Success(-1)
        }
        let right = cpl_wait_pid_file(fs, right_pid_file) catch {
          _ => return Success(-1)
        }
        pids.val = (left, right)
        Success(-2)
      },
    ]
    @Async.race_first(tasks[:])
  })
  assert_eq(cpl_val(out, "race"), -2)
  assert_true(@async.now() - t0 < 20000L)
  let (left, right) = pids.val
  assert_true(left > 0 && right > 0)
  assert_eq(cpl_pid_alive(left), false)
  assert_eq(cpl_pid_alive(right), false)
}

///|
async test "ChildProcess live: timeouts interrupt string() and exit_code() and kill the child" {
  let spawner = @Platform.ChildProcessSpawner::live()
  let fs = @Platform.FileSystem::live()
  let tmp = cpl_val(fs.make_temp_directory(prefix="mbt-cp-timeout"), "temp dir")
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp, recursive=true, force=true))
  })
  for helper in ["string", "exit_code"] {
    let pid_file = tmp + "/\{helper}.pid"
    let cmd = cpl_sh("echo $$ > '\{pid_file}'; exec /bin/sleep 30")
    let t0 = @async.now()
    let out = @Async.timeout(@Concurrent.Duration::millis(300L), () => {
      if helper == "string" {
        spawner.string(cmd).map(_ => 0)
      } else {
        spawner.exit_code(cmd)
      }
    })
    assert_true(out.is_interrupted())
    assert_true(@async.now() - t0 < 20000L)
    // The child may not have written its pid if the timeout won the race to spawn.
    if fs.read_file_string(pid_file) is Success(text) &&
      text.trim().length() > 0 {
      let pid = cpl_parse_pid(text)
      assert_eq(cpl_pid_alive(pid), false)
    }
  }
}

///|
async test "ChildProcess live: is_running turns false for an exited child nobody waited on" {
  let spawner = @Platform.ChildProcessSpawner::live()
  let (out, _) = @Async.with_async_scope(Sequential, 5000, scope => {
    let h = match spawner.spawn(cpl_sh("exit 3"), scope) {
      Success(h) => h
      other => return other.map(_ => (true, true, 0, 0))
    }
    // regression: is_running only read the exit cache that exit_code fills, so
    // it reported true forever for a child that exited unobserved
    let mut running = true
    for _ in 0..<500 {
      match h.is_running() {
        Success(false) => {
          running = false
          break
        }
        Success(true) => @async.sleep(10)
        other => return other.map(_ => (true, true, 0, 0))
      }
    }
    // a long-running child still reports true and is not reaped by the probe
    let sleeper = match
      spawner.spawn(
        @Platform.ChildProcess::make("/bin/sleep", args=["30"][:]),
        scope,
      ) {
      Success(s) => s
      other => return other.map(_ => (true, true, 0, 0))
    }
    let sleeper_running = sleeper.is_running() is Success(true)
    ignore(sleeper.kill(signal=SigKill))
    let sleeper_code = match sleeper.exit_code() {
      Success(c) => c
      other => return other.map(_ => (true, true, 0, 0))
    }
    // the probed exit code is the one exit_code later reports
    let code = match h.exit_code() {
      Success(c) => c
      other => return other.map(_ => (true, true, 0, 0))
    }
    Success((running, sleeper_running, sleeper_code, code))
  })
  assert_eq(cpl_val(out, "is_running probe"), (false, true, -9, 3))
}

///|
async test "ChildProcess live: is_running probe does not truncate an unstarted stdin payload" {
  let spawner = @Platform.ChildProcessSpawner::live()
  let payload = "x".repeat(200000)
  let (out, _) = @Async.with_async_scope(Sequential, 5000, scope => {
    let h = match
      spawner.spawn(
        cpl_sh("wc -c | tr -d ' '").stdin(FromString(payload)),
        scope,
      ) {
      Success(h) => h
      other => return other.map(_ => "")
    }
    for _ in 0..<5 {
      ignore(h.is_running())
    }
    let text = match h.stdout().run_collect() {
      Success(cs) => {
        let sb = StringBuilder()
        for c in cs {
          sb.write_string(@utf8.decode_lossy(c[:]))
        }
        sb.to_string()
      }
      other => return other.map(_ => "")
    }
    ignore(h.exit_code())
    Success(text.trim().to_owned())
  })
  assert_eq(cpl_val(out, "stdin payload"), "200000")
}

///|
async test "ChildProcess live: stream_lines, stream_string with stderr, prefix and shell" {
  let spawner = @Platform.ChildProcessSpawner::live()
  let lines = spawner.stream_lines(
    cpl_sh("printf 'a\\nb\\r\\nc'; printf 'err\\n' >&2"),
  )
  assert_eq(cpl_val(lines.run_collect(), "stream_lines"), ["a", "b", "c"])
  let both = spawner.stream_lines(
    cpl_sh("printf 'out\\n'; sleep 0.05; printf 'err\\n' >&2"),
    include_stderr=true,
  )
  let got = cpl_val(both.run_collect(), "stream_lines include_stderr")
  got.sort()
  assert_eq(got, ["err", "out"])
  // prefix runs the command through a wrapper executable
  let prefixed = @Platform.ChildProcess::make("printf", args=["%s", "x"][:]).prefix(
    "/usr/bin/env",
  )
  assert_eq(cpl_val(spawner.string(prefixed), "prefix env"), "x")
  // shell=true runs through /bin/sh (so builtins resolve) but quotes every
  // word, so arguments are never expanded or injected
  let builtin = @Platform.ChildProcess::make("exit", args=["4"][:]).shell()
  assert_eq(cpl_val(spawner.exit_code(builtin), "shell builtin"), 4)
  let literal = @Platform.ChildProcess::make("echo", args=["$((1 + 2)); id"][:]).shell()
  assert_eq(cpl_val(spawner.string(literal), "shell"), "$((1 + 2)); id\n")
}

///|
/// Spawn a shell that installs `trap_action` for SIGTERM, then records its pid in a file
/// (so the trap is known to be in place) and idles until signalled.
async fn cpl_kill_case(
  trap_action : String,
  kill : async (@Platform.ChildProcessHandle) -> @Concurrent.Outcome[
    Unit,
    @Platform.PlatformError,
  ],
) -> Int32 {
  let spawner = @Platform.ChildProcessSpawner::live()
  let fs = @Platform.FileSystem::live()
  let tmp = cpl_val(fs.make_temp_directory(prefix="mbt-cp-kill"), "temp dir")
  defer @async.protect_from_cancel(() => {
    ignore(fs.remove(tmp, recursive=true, force=true))
  })
  let pid_file = tmp + "/pid"
  let script = "trap '\{trap_action}' TERM; echo $$ > \{pid_file}; while :; do sleep 0.02; done"
  let (out, _) = @Async.with_async_scope(Sequential, 5000, scope => {
    let h = match spawner.spawn(cpl_sh(script), scope) {
      Success(h) => h
      other => return other.map(_ => 0)
    }
    ignore(cpl_wait_pid_file(fs, pid_file))
    match kill(h) {
      Success(_) => ()
      other => return other.map(_ => 0)
    }
    h.exit_code()
  })
  cpl_val(out, "kill case")
}

///|
async test "ChildProcess live: kill(SigTerm) sends only SIGTERM and never escalates to SIGKILL" {
  // The trap takes ~400ms to exit; a kill that escalated (the old 200ms SIGKILL
  // fallback) would report -9 instead of the trap's exit status.
  let code = cpl_kill_case("sleep 0.4; exit 42", h => h.kill())
  assert_eq(code, 42)
  let code = cpl_kill_case("exit 43", h => h.kill(signal=SigTerm))
  assert_eq(code, 43)
}

///|
async test "ChildProcess live: kill force_kill_after escalates to SIGKILL for a child ignoring SIGTERM" {
  let code = cpl_kill_case("", h => {
    h.kill(force_kill_after=@Concurrent.Duration::millis(100L))
  })
  assert_eq(code, -9)
  // A child that exits within the grace period is not escalated.
  let code = cpl_kill_case("exit 44", h => {
    h.kill(force_kill_after=@Concurrent.Duration::seconds(30L))
  })
  assert_eq(code, 44)
}

///|
/// Spawn a shell whose background grandchild keeps the stdio pipes open after the
/// shell itself is killed; returns the grandchild's pid for cleanup.
async fn cpl_with_pipe_holder(
  tag : String,
  body : async (@Platform.ChildProcessHandle, Int32) -> Bool,
) -> Bool {
  let spawner = @Platform.ChildProcessSpawner::live()
  let fs = @Platform.FileSystem::live()
  let tmp = cpl_val(fs.make_temp_directory(prefix="mbt-cp-\{tag}"), "temp dir")
  let pid_file = tmp + "/grandchild.pid"
  let grandchild : Ref[Int32] = { val: 0, }
  defer @async.protect_from_cancel(() => {
    if grandchild.val > 0 {
      ignore(
        spawner.exit_code(
          @Platform.ChildProcess::make(
            "/bin/kill",
            args=["-9", grandchild.val.to_string()][:],
            stderr=Ignore,
          ),
        ),
      )
    }
    ignore(fs.remove(tmp, recursive=true))
  })
  let (out, _) = @Async.with_async_scope(Sequential, 10000, scope => {
    let h = match
      spawner.spawn(
        cpl_sh("sleep 30 & echo ready; echo $! > '\{pid_file}'; exec sleep 30"),
        scope,
      ) {
      Success(h) => h
      other => return other.map(_ => false)
    }
    grandchild.val = cpl_wait_pid_file(fs, pid_file)
    Success(body(h, grandchild.val))
  })
  cpl_val(out, tag)
}

///|
async test "ChildProcess live: kill wakes a stdout read held open by a grandchild" {
  let ended = cpl_with_pipe_holder("read-wake", (h, _) => {
    let text = StringBuilder()
    let ended : Ref[Bool?] = { val: None, }
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        // without the close gate this read waits for the grandchild (30 s)
        ended.val = @async.with_timeout_opt(8000, () => {
          h
          .stdout()
          .run_for_each(c => {
            text.write_string(@utf8.decode_lossy(c[:]))
            Success(())
          })
          is Success(_)
        })
      })
      // kill once the read has seen the output and is pending again
      for i = 0; i < 500 && text.to_string().is_empty(); i = i + 1 {
        @async.sleep(10)
      }
      ignore(h.kill(signal=SigKill))
    })
    ended.val == Some(true) && text.to_string() == "ready\n"
  })
  assert_true(ended)
}

///|
async test "ChildProcess live: kill wakes a stdin write blocked on a full pipe" {
  let woken = cpl_with_pipe_holder("write-wake", (h, _) => {
    let result : Ref[Bool?] = { val: None, }
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        // nobody reads stdin, so the pipe fills after ~64 KiB and the write blocks
        let big = Bytes::make(1 << 20, b'x')
        result.val = @async.with_timeout_opt(8000, () => {
          @Stream.Stream::from_view([big][:]).run(h.stdin()) is Success(_)
        })
      })
      ignore(h.kill(signal=SigKill))
    })
    result.val == Some(false)
  })
  assert_true(woken)
}
