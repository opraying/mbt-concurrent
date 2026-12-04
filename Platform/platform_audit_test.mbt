///|
test "ChildProcess::prefix and shell rewrite Standard commands and the left pipeline stage" {
  let base = @Platform.ChildProcess::make("ls", args=["-l"][:])
  let wrapped = base.prefix("env", args=["FOO=1"][:])
  match wrapped {
    Standard(s) => {
      assert_eq(s.program, "env")
      assert_eq(s.arguments, ["FOO=1", "ls", "-l"])
      assert_false(s.shell)
    }
    _ => fail("expected Standard")
  }
  // prefixes nest outermost-last
  match wrapped.prefix("sudo") {
    Standard(s) => assert_eq(s.arguments, ["env", "FOO=1", "ls", "-l"])
    _ => fail("expected Standard")
  }
  match base.pipe_to(@Platform.ChildProcess::make("wc")).prefix("nice") {
    Piped(Standard(left), Standard(right), _) => {
      assert_eq((left.program, left.arguments), ("nice", ["ls", "-l"]))
      assert_eq(right.program, "wc")
    }
    _ => fail("expected the left stage to be prefixed")
  }
  match base.shell() {
    Standard(s) => assert_true(s.shell)
    _ => fail("expected Standard")
  }
  match base.shell().shell(enabled=false) {
    Standard(s) => assert_false(s.shell)
    _ => fail("expected Standard")
  }
}

///|
test "CommandLine::quote_word quotes plain words and unwraps secrets" {
  assert_eq(@Platform.CommandLine::quote_word(Plain("simple")), "simple")
  assert_eq(@Platform.CommandLine::quote_word(Plain("a b")), "'a b'")
  assert_eq(
    @Platform.CommandLine::quote_word(Secret(@Config.Redacted::make("p w"))),
    "'p w'",
  )
  // the quoted word round-trips through split
  for word in ["", "a b", "x'y\"z", "$HOME", "tab\there"] {
    let quoted = @Platform.CommandLine::quote_word(Plain(word))
    assert_eq(quoted, @Platform.CommandLine::quote(word))
    assert_eq(@Platform.CommandLine::parse(quoted), [word], msg=quoted)
  }
}

///|
test "HostPlatform::from_name and UserDirectories::from_platform" {
  assert_eq(@Platform.HostPlatform::from_name("linux"), Some(Linux))
  assert_eq(@Platform.HostPlatform::from_name("darwin"), Some(MacOS))
  assert_eq(@Platform.HostPlatform::from_name("macos"), Some(MacOS))
  assert_eq(@Platform.HostPlatform::from_name("win32"), Some(Windows))
  assert_eq(@Platform.HostPlatform::from_name("windows"), Some(Windows))
  assert_eq(@Platform.HostPlatform::from_name("Linux"), None)
  assert_eq(@Platform.HostPlatform::from_name(""), None)
  let dirs = @Platform.UserDirectories::from_platform(
    "linux",
    env=Map([("HOME", "/home/ada")]),
  )
  assert_eq(dirs.config("app"), "/home/ada/.config/app")
  // Like Effect, any other platform name uses the XDG rules.
  let plan9 = @Platform.UserDirectories::from_platform(
    "plan9",
    env=Map([("HOME", "/usr/glenda")]),
  )
  assert_eq(plan9.config("app"), "/usr/glenda/.config/app")
}

///|
test "Path::to_namespaced_path is the identity on POSIX" {
  let path = @Platform.Path::posix()
  assert_eq(path.to_namespaced_path("/a/b"), "/a/b")
  assert_eq(path.to_namespaced_path("rel"), "rel")
}

///|
async test "FileSystem::link, chown and the memory, noop and posix-path layers" {
  let fs = @Platform.FileSystem::memory()
  ignore(fs.write_file_string("/a.txt", "one"))
  assert_eq(fs.link("/a.txt", "/b.txt"), Success(()))
  // a hard link shares content with its source
  ignore(fs.write_file_string("/a.txt", "two"))
  assert_eq(fs.read_file_string("/b.txt"), Success("two"))
  match fs.link("/missing", "/c.txt") {
    Failure(e) => assert_eq(e.kind(), Some(NotFound))
    other => fail("expected NotFound, got \{other.map(_ => ())}")
  }
  match fs.link("/a.txt", "/b.txt") {
    Failure(e) => assert_eq(e.kind(), Some(AlreadyExists))
    other => fail("expected AlreadyExists, got \{other.map(_ => ())}")
  }
  ignore(fs.chown("/a.txt", 1, 2))
  match fs.chown("/missing", 1, 2) {
    Failure(e) => assert_eq(e.kind(), Some(NotFound))
    other => fail("expected NotFound, got \{other.map(_ => ())}")
  }
  let layer : @Layer.Layer[@Platform.PlatformError] = @Platform.FileSystem::layer_memory().provide_merge(
    @Platform.Path::layer_posix(),
  )
  let (res, _) = @Layer.with_layer(layer, ctx => {
    let has_fs = ctx.get(@Platform.FileSystem::tag()) is Some(_)
    let has_path = ctx.get(@Platform.Path::tag()) is Some(_)
    Success((has_fs, has_path))
  })
  assert_eq(res, Success((true, true)))
  let (noop, _) = @Layer.with_layer(
    (@Platform.FileSystem::layer_noop() : @Layer.Layer[@Platform.PlatformError]),
    ctx => {
      match ctx.get(@Platform.FileSystem::tag()) {
        Some(noop_fs) => Success(noop_fs.exists("/anything"))
        None => Success(Success(true))
      }
    },
  )
  assert_true(
    noop is Success(Success(false) | Failure(_)),
    msg=@debug.to_string(noop),
  )
}

///|
async test "StdioMemoryHandle::stdout_bytes returns the raw bytes written" {
  let (stdio, handle) = @Platform.Stdio::memory()
  ignore(stdio.write_stdout("h\u{E9}"))
  assert_eq(handle.stdout_bytes(), b"h\xc3\xa9")
  assert_eq(handle.stdout_string(), "h\u{E9}")
}
