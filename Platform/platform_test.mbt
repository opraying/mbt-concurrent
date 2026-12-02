///|
test "PlatformError constructors, message formatting, and predicates" {
  let e1 = @Platform.PlatformError::system_error(
    NotFound,
    module_name="FileSystem",
    method_name="read_file",
    description="No such file",
    path_or_descriptor="/tmp/missing.txt",
  )
  assert_true(e1.is_not_found())
  assert_false(e1.is_unsupported())
  assert_eq(e1.kind(), Some(@Platform.SystemErrorKind::NotFound))
  assert_eq(
    e1.message(),
    "NotFound: FileSystem.read_file (/tmp/missing.txt): No such file",
  )

  let e2 = @Platform.PlatformError::bad_argument(
    module_name="Path",
    method_name="from_file_url",
    description="must use file: scheme",
  )
  assert_eq(e2.kind(), None)
  assert_false(e2.is_not_found())
  assert_eq(e2.message(), "Path.from_file_url: must use file: scheme")

  let e3 = @Platform.PlatformError::unsupported(
    module_name="FileSystem",
    method_name="chown",
  )
  assert_true(e3.is_unsupported())
}

///|
test "Path POSIX operations, URL conversions, and resolve_within" {
  let p = @Platform.Path::posix()
  assert_eq(p.sep(), "/")
  assert_true(p.is_absolute("/usr/bin"))
  assert_false(p.is_absolute("usr/bin"))
  assert_eq(p.normalize("/a/b/../c/./d/"), "/a/c/d/")
  assert_eq(p.join(["/a", "b", "../c"][:]), "/a/c")
  assert_eq(p.resolve(["/a/b", "../c", "d"][:]), "/a/c/d")
  assert_eq(p.relative("/a/b/c", "/a/d/e"), "../../d/e")
  assert_eq(p.dirname("/a/b/file.txt"), "/a/b")
  assert_eq(p.basename("/a/b/file.txt", suffix=".txt"), "file")
  assert_eq(p.extname("/a/b/file.tar.gz"), ".gz")

  let parsed = p.parse("/home/user/doc.md")
  assert_eq(parsed.root, "/")
  assert_eq(parsed.dir, "/home/user")
  assert_eq(parsed.base, "doc.md")
  assert_eq(parsed.ext, ".md")
  assert_eq(parsed.name, "doc")
  assert_eq(p.format(parsed), "/home/user/doc.md")

  let within_ok = p.resolve_within("/srv/app", "public/index.html")
  assert_eq(within_ok, Some("/srv/app/public/index.html"))
  assert_eq(p.resolve_within("/srv/app", "../../etc/passwd"), None)

  let url = p.to_file_url("/tmp/hello world/a%b.txt")
  assert_eq(url, "file:///tmp/hello%20world/a%25b.txt")
  let back = p.from_file_url(url[:])
  assert_eq(back, "/tmp/hello world/a%b.txt")
}

///|
async test "FileSystem::memory CRUD, OpenFlag, File handle, symlinks, copy, stream, sink, and scoped temp" {
  let fs = @Platform.FileSystem::memory()
  assert_eq(
    fs.make_directory("/work/sub", recursive=true),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(fs.exists("/work/sub"), @Concurrent.Outcome::Success(true))
  assert_eq(
    fs.write_file_string("/work/sub/hello.txt", "hello"),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    fs.append("/work/sub/hello.txt", b" world"[:]),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    fs.read_file_string("/work/sub/hello.txt"),
    @Concurrent.Outcome::Success("hello world"),
  )

  // Exclusive flag fails when file exists
  match fs.write_file_string("/work/sub/hello.txt", "dup", flag=WX) {
    Failure(err) =>
      assert_eq(err.kind(), Some(@Platform.SystemErrorKind::AlreadyExists))
    other => fail("expected AlreadyExists, got \{other}")
  }

  // Symlink, lstat, stat, read_link, real_path
  assert_eq(
    fs.symlink("/work/sub/hello.txt", "/work/link.txt"),
    @Concurrent.Outcome::Success(()),
  )
  match fs.lstat("/work/link.txt") {
    Success(info) => assert_eq(info.file_type, @Platform.FileType::SymbolicLink)
    other => fail("expected lstat SymbolicLink, got \{other}")
  }
  match fs.stat("/work/link.txt") {
    Success(info) => {
      assert_eq(info.file_type, @Platform.FileType::File)
      assert_eq(info.size, 11L)
    }
    other => fail("expected stat File, got \{other}")
  }
  assert_eq(
    fs.read_link("/work/link.txt"),
    @Concurrent.Outcome::Success("/work/sub/hello.txt"),
  )
  assert_eq(
    fs.real_path("/work/link.txt"),
    @Concurrent.Outcome::Success("/work/sub/hello.txt"),
  )

  // Scoped File handle read/write/seek/truncate
  let (open_res, _) = @Async.with_async_scope(Sequential, 2000, scope => {
    let f = match fs.open("/work/sub/pos.bin", scope, flag=WPlus) {
      Success(file) => file
      other => return other.map(_ => "")
    }
    ignore(f.write_all(b"abcdef"[:]))
    ignore(f.seek(2L, Start))
    ignore(f.write_all(b"XY"[:]))
    ignore(f.seek(0L, Start))
    match f.read_alloc(10) {
      Success(Some(bytes)) => Success(@utf8.decode_lossy(bytes[:]))
      Success(None) => Success("")
      other => other.map(_ => "")
    }
  })
  assert_eq(open_res, @Concurrent.Outcome::Success("abXYef"))

  // Stream + Sink bridge
  assert_eq(
    @Stream.Stream::from_view([b"chunk1-", b"chunk2-", b"chunk3"][:]).run(
      fs.sink("/work/streamed.txt"),
    ),
    @Concurrent.Outcome::Success(()),
  )
  let chunks = match
    fs
    .stream("/work/streamed.txt", chunk_size=7, offset=7L, bytes_to_read=13L)
    .run_collect() {
    Success(cs) => cs
    other => fail("expected stream chunks, got \{other}")
  }
  assert_eq(chunks.length(), 2)
  assert_eq(@utf8.decode_lossy(chunks[0][:]), "chunk2-")
  assert_eq(@utf8.decode_lossy(chunks[1][:]), "chunk3")

  // Recursive copy & rename
  assert_eq(
    fs.copy("/work/sub", "/work/sub_copy"),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(
    fs.read_file_string("/work/sub_copy/hello.txt"),
    @Concurrent.Outcome::Success("hello world"),
  )
  assert_eq(
    fs.rename("/work/sub_copy", "/work/sub_moved"),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(fs.exists("/work/sub_copy"), @Concurrent.Outcome::Success(false))
  assert_eq(
    fs.read_file_string("/work/sub_moved/hello.txt"),
    @Concurrent.Outcome::Success("hello world"),
  )

  // Scoped temp directory is cleaned up when scope closes
  let temp_dir_ref = Ref("")
  let (tmp_out, _) = @Async.with_async_scope(Sequential, 2000, scope => {
    match fs.make_temp_directory_scoped(scope, prefix="test") {
      Success(d) => {
        temp_dir_ref.val = d
        ignore(fs.write_file_string(d + "/a.txt", "temp"))
        fs.exists(d + "/a.txt")
      }
      other => other.map(_ => false)
    }
  })
  assert_eq(tmp_out, @Concurrent.Outcome::Success(true))
  assert_eq(fs.exists(temp_dir_ref.val), @Concurrent.Outcome::Success(false))

  // Noop FileSystem
  let noop = @Platform.FileSystem::make_noop()
  assert_eq(noop.exists("/anything"), @Concurrent.Outcome::Success(false))
  assert_eq(noop.remove("/anything"), @Concurrent.Outcome::Success(()))
}

///|
async test "FileSystem-backed atomic KeyValueStore and Layer on memory FS" {
  let fs = @Platform.FileSystem::memory()
  let layer = @Platform.layer_kv_file_system("/kv").provide_merge(fs.layer())
  let (res, _) = @Layer.with_layer(layer, ctx => {
    let kv = match ctx.get(@Platform.key_value_store_tag()) {
      Some(s) => s
      None =>
        return Failure(
          @Platform.PlatformError::bad_argument(
            module_name="Test",
            method_name="kv",
            description="missing kv",
          ),
        )
    }
    ignore(kv.set("plain", "v1"))
    ignore(kv.set("plain", "v2"))
    ignore(kv.set("ns/a:b?c", "special"))
    ignore(kv.set(".leading-dot", "dotval"))
    ignore(kv.set("键/値", "unicode"))
    let v_plain = match kv.get("plain") {
      Success(Some(v)) => v
      _ => ""
    }
    let v_special = match kv.get("ns/a:b?c") {
      Success(Some(v)) => v
      _ => ""
    }
    let v_dot = match kv.get(".leading-dot") {
      Success(Some(v)) => v
      _ => ""
    }
    let v_uni = match kv.get("键/値") {
      Success(Some(v)) => v
      _ => ""
    }
    let ks = match kv.keys() {
      Success(list) => list
      _ => []
    }
    // Invalid key returns CodecError
    let invalid_ok = match kv.set("", "bad") {
      Failure(@Persistence.StoreError::CodecError(_)) => true
      _ => false
    }
    ignore(kv.remove("plain"))
    let after_rm = match kv.get("plain") {
      Success(None) => true
      _ => false
    }
    ignore(kv.clear())
    let after_clear = match kv.keys() {
      Success(list) => list.is_empty()
      _ => false
    }
    Success(
      (
        v_plain,
        v_special,
        v_dot,
        v_uni,
        ks.length(),
        invalid_ok,
        after_rm,
        after_clear,
      ),
    )
  })
  assert_eq(
    res,
    @Concurrent.Outcome::Success(
      ("v2", "special", "dotval", "unicode", 4, true, true, true),
    ),
  )
}

///|
async test "ConfigProvider dotenv and directory loaders over memory FS" {
  let fs = @Platform.FileSystem::memory()
  ignore(fs.make_directory("/cfg/db", recursive=true))
  ignore(
    fs.write_file_string(
      "/cfg/.env", "HOST=localhost\nPORT=8080\nURL=http://${HOST}:${PORT}/api\n",
    ),
  )
  let provider = match
    @Platform.config_provider_from_dot_env_file(fs, path="/cfg/.env") {
    Success(p) => p
    other => fail("expected dotenv provider, got \{other.map(_ => ())}")
  }
  assert_eq(provider.load(@Config.Config::string("HOST")), Ok("localhost"))
  assert_eq(provider.load(@Config.Config::port("PORT")), Ok(8080))
  assert_eq(
    provider.load(@Config.Config::string("URL")),
    Ok("http://localhost:8080/api"),
  )

  ignore(fs.write_file_string("/cfg/db/host", "db.internal\n"))
  ignore(fs.write_file_string("/cfg/db/port", "5432\n"))
  let dir_provider = match
    @Platform.config_provider_from_dir(fs, root_path="/cfg/db") {
    Success(p) => p
    other => fail("expected dir provider, got \{other.map(_ => ())}")
  }
  assert_eq(
    dir_provider.load(@Config.Config::string("host")),
    Ok("db.internal"),
  )
  assert_eq(dir_provider.load(@Config.Config::port("port")), Ok(5432))
}

///|
test "UserDirectories across Linux, macOS, Windows, and XDG overrides" {
  let linux = @Platform.UserDirectories::make(
    platform=Linux,
    env=Map([("HOME", "/home/ada")]),
  )
  assert_eq(linux.home(), "/home/ada")
  assert_eq(linux.config("myapp"), "/home/ada/.config/myapp")
  assert_eq(linux.data("myapp"), "/home/ada/.local/share/myapp")
  assert_eq(linux.cache("myapp"), "/home/ada/.cache/myapp")
  assert_eq(linux.state("myapp"), "/home/ada/.local/state/myapp")

  // XDG absolute overrides native; relative XDG is ignored
  let xdg = @Platform.UserDirectories::make(
    platform=MacOS,
    env=Map([
      ("HOME", "/Users/ada"),
      ("XDG_CONFIG_HOME", "/etc/custom-cfg"),
      ("XDG_CACHE_HOME", "relative/ignored"),
    ]),
  )
  assert_eq(xdg.config("myapp"), "/etc/custom-cfg/myapp")
  assert_eq(xdg.cache("myapp"), "/Users/ada/Library/Caches/myapp")
  assert_eq(xdg.data("myapp"), "/Users/ada/Library/Application Support/myapp")

  let win = @Platform.UserDirectories::make(
    platform=Windows,
    env=Map([("USERPROFILE", "C:\\Users\\ada")]),
  )
  assert_eq(win.config("myapp"), "C:\\Users\\ada\\AppData\\Roaming\\myapp")
  assert_eq(win.cache("myapp"), "C:\\Users\\ada\\AppData\\Local\\myapp\\Cache")
  assert_eq(win.state("myapp"), "C:\\Users\\ada\\AppData\\Local\\myapp")

  // Missing HOME fails with NotFound
  let missing = @Platform.UserDirectories::make(platform=Linux, env=Map([]))
  let got_not_found = try {
    let _ = missing.home()
    false
  } catch {
    err => err.is_not_found()
  }
  assert_true(got_not_found)
}

///|
test "CommandLine quoting, joining, and secret redaction" {
  assert_eq(@Platform.CommandLine::quote("simple-arg_1"), "simple-arg_1")
  assert_eq(@Platform.CommandLine::quote("it's"), "'it'\\''s'")
  assert_eq(@Platform.CommandLine::quote("it's", format=PowerShell), "'it''s'")
  assert_eq(
    @Platform.CommandLine::quote("C:\\My Files\\", format=Windows),
    "\"C:\\My Files\\\\\"",
  )
  let words : Array[@Platform.CommandLineWord] = [
    Plain("curl"),
    Plain("-H"),
    Secret(@Config.Redacted::make("Bearer top-secret")),
  ]
  assert_eq(
    @Platform.CommandLine::join_words(words[:]),
    "curl -H 'Bearer top-secret'",
  )
  assert_eq(@Platform.CommandLine::display(words[:]), "curl -H '<redacted>'")
  let has_nul_err = try {
    let _ = @Platform.CommandLine::quote("bad\u{0000}arg")
    false
  } catch {
    @Platform.CommandLineError(reason=NulCharacter, ..) => true
    _ => false
  }
  assert_true(has_nul_err)
}

///|
async test "Stdio and Terminal in-memory services and layers" {
  let (stdio, handle) = @Platform.Stdio::memory(
    args=["app", "--flag"][:],
    stdin_chunks=[b"first\nsec", b"ond\n"][:],
    stdout_is_terminal=true,
  )
  assert_eq(stdio.args(), @Concurrent.Outcome::Success(["app", "--flag"]))
  assert_eq(stdio.stdout_is_terminal(), @Concurrent.Outcome::Success(true))
  assert_eq(stdio.stdin_is_terminal(), @Concurrent.Outcome::Success(false))
  assert_eq(
    stdio.stdin_lines().run_collect(),
    @Concurrent.Outcome::Success(["first", "second"]),
  )
  assert_eq(stdio.write_stdout("out-1\n"), @Concurrent.Outcome::Success(()))
  assert_eq(stdio.write_stderr("err-1\n"), @Concurrent.Outcome::Success(()))
  assert_eq(handle.stdout_string(), "out-1\n")
  assert_eq(handle.stderr_string(), "err-1\n")

  let (term, term_handle) = @Platform.Terminal::memory(
    lines=["alice", "bob"][:],
    inputs=[
        @Platform.UserInput::{
          input: Some("a"),
          key: @Platform.TerminalKey::{
            name: "a",
            ctrl: false,
            meta: false,
            shift: false,
          },
        },
      ][:],
    columns=120,
    rows=40,
  )
  assert_eq(term.columns(), @Concurrent.Outcome::Success(120))
  assert_eq(term.rows(), @Concurrent.Outcome::Success(40))
  assert_eq(term.read_line(), @Concurrent.Outcome::Success("alice"))
  assert_eq(term.read_line(), @Concurrent.Outcome::Success("bob"))
  match term.read_line() {
    Failure(@Platform.QuitError(_)) => ()
    other => fail("expected QuitError on EOF, got \{other}")
  }
  assert_eq(term.display("hello terminal"), @Concurrent.Outcome::Success(()))
  assert_eq(term_handle.output(), "hello terminal")

  // Terminal derived from Stdio
  let term_from_stdio = @Platform.Terminal::from_stdio(stdio)
  assert_eq(term_from_stdio.read_line(), @Concurrent.Outcome::Success("first"))
  assert_eq(
    term_from_stdio.display("via-term"),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(handle.stdout_string(), "out-1\nvia-term")
}

///|
async test "ChildProcess command builder and mock ChildProcessSpawner" {
  let cmd = @Platform.ChildProcess::make("echo", args=["hello"][:])
    .arg("world")
    .env("FOO", "bar")
    .cwd("/tmp")
    .pipe_to(@Platform.ChildProcess::make("tr", args=["a-z", "A-Z"][:]))
  assert_true(cmd.is_piped())
  assert_false(cmd.is_standard())

  let spawner = @Platform.ChildProcessSpawner::mock(c => {
    match c {
      Piped(_, _, _) =>
        Success(
          @Platform.MockProcessOutput::text(
            stdout="HELLO WORLD\n",
            stderr="diag\n",
            exit_code=0,
            pid=42,
          ),
        )
      Standard(s) =>
        Success(
          @Platform.MockProcessOutput::text(
            stdout=s.program + ":" + s.arguments.join(","),
            exit_code=7,
            pid=99,
          ),
        )
    }
  })
  assert_eq(spawner.string(cmd), @Concurrent.Outcome::Success("HELLO WORLD\n"))
  assert_eq(
    spawner.lines(cmd, include_stderr=true),
    @Concurrent.Outcome::Success(["HELLO WORLD", "diag"]),
  )
  assert_eq(
    spawner.exit_code(@Platform.ChildProcess::make("tool", args=["x"][:])),
    @Concurrent.Outcome::Success(7),
  )
}

///|
async test "Runtime run_main_with_code, teardown, scope finalizers, and error reporting" {
  let clock = @Concurrent.TestClock::new()
  let (env, log_sink, _console) = @Async.Env::test_env(clock)
  let finalized = Ref(false)

  // Success -> exit code 0, finalizers run
  let (ok_exit, ok_code) = @Platform.Runtime::run_main_with_code(
    (_env, scope) => {
      ignore(
        scope.add_finalizer("cleanup", _ => {
          finalized.val = true
          Ok(())
        }),
      )
      (@Concurrent.Exit::succeed(42) : @Concurrent.Exit[Int32, String])
    },
    env~,
    install_signals=false,
  )
  assert_eq(ok_exit, @Concurrent.Exit::succeed(42))
  assert_eq(ok_code, 0)
  assert_true(finalized.val)

  // Typed failure -> custom error_exit_code + logged via Env
  let (_fail_exit, fail_code) = @Platform.Runtime::run_main_with_code(
    (_env, _scope) => {
      (@Concurrent.Exit::fail("boom") : @Concurrent.Exit[Unit, String])
    },
    env~,
    install_signals=false,
    render_error=e => e,
    error_exit_code=e => if e == "boom" { 42 } else { 2 },
  )
  assert_eq(fail_code, 42)
  assert_true(log_sink.entries().length() > 0)

  // Interrupt-only -> exit code 130 (no error logged)
  let logs_before = log_sink.entries().length()
  let (_int_exit, int_code) = @Platform.Runtime::run_main_with_code(
    (_env, _scope) => {
      (
        @Concurrent.Exit::interrupt(Shutdown("sigint")) :
        @Concurrent.Exit[Unit, String])
    },
    env~,
    install_signals=false,
  )
  assert_eq(int_code, 130)
  assert_eq(log_sink.entries().length(), logs_before)

  // Reusable make_run_main with custom teardown
  let recorded_code = Ref(-1)
  let runner = @Platform.Runtime::make_run_main(
    code => recorded_code.val = code,
    install_signals=false,
  )
  runner.run(
    (_env, _scope) => {
      (@Concurrent.Exit::fail("err") : @Concurrent.Exit[Unit, String])
    },
    env~,
    disable_error_reporting=true,
    teardown=(_exit, on_exit) => on_exit(99),
  )
  assert_eq(recorded_code.val, 99)
}

///|
async test "ChildProcessSpawner::mock reports the exit code of the signal kill delivered" {
  let spawner = @Platform.ChildProcessSpawner::mock(_ => {
    Success(@Platform.MockProcessOutput::text(stdout="x"))
  })
  let (out, _) = @Async.with_async_scope(Sequential, 1000, scope => {
    let h = match spawner.spawn(@Platform.ChildProcess::make("p"), scope) {
      Success(h) => h
      other => return other.map(_ => 0)
    }
    match h.kill(signal=SigInt) {
      Success(_) => h.exit_code()
      other => other.map(_ => 0)
    }
  })
  guard out is Success(code) else { fail("mock kill: \{out}") }
  assert_eq(code, -2)
}
