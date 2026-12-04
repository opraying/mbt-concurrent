///|
fn[A, E : @debug.Debug] parity_ok_pf(
  out : @Concurrent.Outcome[A, E],
) -> A raise {
  match out {
    Success(v) => v
    Failure(e) | FailureWithCleanup(e, _) =>
      fail("expected Success, got Failure(\{@debug.to_string(e)})")
    Interrupted(r) | InterruptedWithCleanup(r, _) =>
      fail("expected Success, got Interrupted(\{@debug.to_string(r)})")
    Defect(d) => fail("expected Success, got Defect(\{d.message})")
  }
}

///|
test "Platform/Effect Path::format edge cases (root empty + dir slash, name+ext, trailing slash)" {
  let p = @Platform.Path::posix()
  // As Node / Effect path.format: "/" is added unless dir is the root itself.
  assert_eq(
    p.format({ root: "", dir: "/", base: "a", ext: "", name: "", }),
    "//a",
  )
  assert_eq(
    p.format({ root: "/", dir: "", base: "a", ext: "", name: "", }),
    "/a",
  )
  assert_eq(
    p.format({ root: "/", dir: "/", base: "a", ext: "", name: "", }),
    "/a",
  )
  assert_eq(
    p.format({ root: "/", dir: "/", base: "", ext: ".txt", name: "hello", }),
    "/hello.txt",
  )
  assert_eq(
    p.format({ root: "", dir: "/a/b/", base: "c.md", ext: "", name: "", }),
    "/a/b//c.md",
  )
  assert_eq(
    p.format({ root: "", dir: "", base: "", ext: "ts", name: "index", }),
    "index.ts",
  )
  assert_eq(
    p.format({ root: "", dir: "", base: "", ext: ".ts", name: "index", }),
    "index.ts",
  )
}

///|
test "Platform/Effect Path::resolve_within lexical containment & traversal rejection" {
  let p = @Platform.Path::posix()
  assert_eq(
    p.resolve_within("/srv/app", "src/index.ts"),
    Some("/srv/app/src/index.ts"),
  )
  assert_eq(
    p.resolve_within("/srv/app/", "src/index.ts"),
    Some("/srv/app/src/index.ts"),
  )
  assert_eq(p.resolve_within("/srv/app", "."), Some("/srv/app"))
  assert_eq(p.resolve_within("/srv/app", ""), Some("/srv/app"))
  assert_eq(p.resolve_within("/srv/app", "..foo"), Some("/srv/app/..foo"))
  assert_eq(p.resolve_within("/", "etc/passwd"), Some("/etc/passwd"))

  assert_eq(p.resolve_within("/srv/app", "../app-other/x.ts"), None)
  assert_eq(p.resolve_within("/srv/app", "a/../../b"), None)
  assert_eq(p.resolve_within("/srv/app", "/etc/passwd"), None)
}

///|
test "Platform/Effect Path::from_file_url uppercase LOCALHOST, percent decoding, %00/%2F & malformed rejection" {
  let p = @Platform.Path::posix()
  assert_eq(p.from_file_url("file:///tmp/a%20b"), "/tmp/a b")
  assert_eq(p.from_file_url("file://localhost/tmp/file.txt"), "/tmp/file.txt")
  assert_eq(p.from_file_url("file://LOCALHOST/tmp/file.txt"), "/tmp/file.txt")
  assert_eq(p.from_file_url("FILE://LocalHost/tmp/a%20b"), "/tmp/a b")

  for
    bad in [
      "http:///tmp/a", "file://otherhost/tmp/a", "file:///tmp/%", "file:///tmp/%ZZ",
      "file:///tmp/a%2Fb",
    ] {
    let is_bad_arg = try {
      let _ = p.from_file_url(bad[:])
      false
    } catch {
      @Platform.PlatformError::BadArgument(
        module_name="Path",
        method_name="fromFileUrl",
        ..
      ) => true
      _ => false
    }
    assert_true(is_bad_arg)
  }
  // Like Effect (decodeURIComponent after URL parsing), an encoded NUL decodes.
  assert_eq(p.from_file_url("file:///tmp/a%00b"), "/tmp/a\u{0000}b")
  assert_eq(p.from_file_url("file:///a/./b/../c"), "/a/c")
}

///|
async test "Platform/Effect File::seek negative offsets rejected with BadArgument while preserving cursor" {
  let fs = @Platform.FileSystem::memory()
  let _ = parity_ok_pf(
    fs.write_file_string("/tmp/seek.txt", "lorem ipsum dolor sit amet"),
  )
  let (res, _) = @Async.with_async_scope(Sequential, 2000, scope => {
    let file = match fs.open("/tmp/seek.txt", scope) {
      Success(f) => f
      other => return other.map(_ => false)
    }
    let buf = FixedArray::make(5, b'\x00')
    guard file.read(buf) is Success(5) else { return Success(false) }

    // Negative seek from Start and Current past 0 must fail with BadArgument
    for pair in [(-1L, @Platform.SeekMode::Start), (-6L, Current)] {
      match file.seek(pair.0, pair.1) {
        Failure(BadArgument(module_name="FileSystem", ..)) => ()
        _ => return Success(false)
      }
      // Cursor must remain untouched at 5
      guard file.seek(0L, Current) is Success(5L) else { return Success(false) }
    }

    // Subsequent read continues from cursor 5 (" ipsu")
    guard file.read(buf) is Success(5) else { return Success(false) }
    guard file.seek(0L, Current) is Success(10L) else { return Success(false) }
    // Seeking backwards to exact 0 succeeds
    guard file.seek(-10L, Current) is Success(0L) else { return Success(false) }
    Success(true)
  })
  assert_eq(res, @Concurrent.Outcome::Success(true))
}

///|
async test "Platform/Effect File::read_alloc and File::read reject negative position/size without moving cursor" {
  let fs = @Platform.FileSystem::memory()
  let _ = parity_ok_pf(fs.write_file_string("/tmp/neg.txt", "lorem ipsum"))
  let (res, _) = @Async.with_async_scope(Sequential, 2000, scope => {
    let file = match fs.open("/tmp/neg.txt", scope) {
      Success(f) => f
      other => return other.map(_ => false)
    }
    guard file.read_alloc(6) is Success(Some(_)) else { return Success(false) }
    // Negative size fails with BadArgument without moving cursor
    guard file.read_alloc(-1) is Failure(BadArgument(..)) else {
      return Success(false)
    }
    // Negative position in read_alloc fails with BadArgument without moving cursor
    guard file.read_alloc(2, position=-1L) is Failure(BadArgument(..)) else {
      return Success(false)
    }
    // Negative position in read fails with BadArgument without moving cursor
    let buf = FixedArray::make(2, b'\x00')
    guard file.read(buf, position=-5L) is Failure(BadArgument(..)) else {
      return Success(false)
    }
    // Cursor is still 6 and next read yields "ipsum"
    guard file.seek(0L, Current) is Success(6L) else { return Success(false) }
    match file.read_alloc(5) {
      Success(Some(bytes)) => Success(@utf8.decode_lossy(bytes[:]) == "ipsum")
      _ => Success(false)
    }
  })
  assert_eq(res, @Concurrent.Outcome::Success(true))
}

///|
async test "Platform/Effect File::read_alloc(0) returns None without moving cursor & positional reads preserve cursor" {
  let fs = @Platform.FileSystem::memory()
  let _ = parity_ok_pf(
    fs.write_file_string("/tmp/pos.txt", "lorem ipsum dolar sit amet"),
  )
  let (res, _) = @Async.with_async_scope(Sequential, 2000, scope => {
    let file = match fs.open("/tmp/pos.txt", scope) {
      Success(f) => f
      other => return other.map(_ => false)
    }
    guard file.read_alloc(6) is Success(Some(first)) else {
      return Success(false)
    }
    guard @utf8.decode_lossy(first[:]) == "lorem " else {
      return Success(false)
    }
    guard file.read_alloc(0) is Success(None) else { return Success(false) }
    guard file.seek(0L, Current) is Success(6L) else { return Success(false) }

    // Positional reads do not affect cursor
    let buf = FixedArray::make(5, b'\x00')
    guard file.read(buf, position=12L) is Success(5) else {
      return Success(false)
    }
    guard file.read_alloc(4, position=18L) is Success(Some(sit)) else {
      return Success(false)
    }
    guard @utf8.decode_lossy(sit[:]) == "sit " else { return Success(false) }

    // Sequential read resumes at cursor 6 -> "ipsum"
    match file.read_alloc(5) {
      Success(Some(next)) => Success(@utf8.decode_lossy(next[:]) == "ipsum")
      _ => Success(false)
    }
  })
  assert_eq(res, @Concurrent.Outcome::Success(true))
}

///|
async test "Platform/Effect File append mode maintains independent read cursor & truncate clamps cursor" {
  let fs = @Platform.FileSystem::memory()
  let (res, _) = @Async.with_async_scope(Sequential, 2000, scope => {
    let f = match fs.open("/tmp/aplus.txt", scope, flag=APlus) {
      Success(h) => h
      other => return other.map(_ => false)
    }
    let _ = f.write_all(b"foo"[:])
    guard f.seek(0L, Start) is Success(0L) else { return Success(false) }
    guard f.read_alloc(1) is Success(Some(c1)) else { return Success(false) }
    guard @utf8.decode_lossy(c1[:]) == "f" else { return Success(false) }
    // Append write goes to end without moving read cursor (still at 1)
    let _ = f.write_all(b"bar"[:])
    guard f.read_alloc(2) is Success(Some(c2)) else { return Success(false) }
    guard @utf8.decode_lossy(c2[:]) == "oo" else { return Success(false) }

    // Truncate clamps cursor on non-append handle
    let w = match fs.open("/tmp/trunc.txt", scope, flag=WPlus) {
      Success(h) => h
      other => return other.map(_ => false)
    }
    let _ = w.write_all(b"abcdefghij"[:])
    guard w.truncate(length=5L) is Success(_) else { return Success(false) }
    guard w.seek(0L, Current) is Success(5L) else { return Success(false) }
    Success(true)
  })
  assert_eq(res, @Concurrent.Outcome::Success(true))
  assert_eq(parity_ok_pf(fs.read_file_string("/tmp/aplus.txt")), "foobar")
}

///|
async test "Platform/Effect FileSystem::memory trailing slash normalization (stat dir/, remove file/, stat file/child -> BadResource)" {
  let fs = @Platform.FileSystem::memory()
  let _ = parity_ok_pf(fs.make_directory("/work/dir/", recursive=true))
  let _ = parity_ok_pf(fs.write_file_string("/work/file", "content"))

  // stat("dir/") succeeds and reports Directory
  let info = parity_ok_pf(fs.stat("/work/dir/"))
  assert_eq(info.file_type, @Platform.FileType::Directory)

  // stat("file/") fails with BadResource
  match fs.stat("/work/file/") {
    Failure(SystemError(kind=BadResource, ..)) => ()
    other => fail("expected BadResource for stat(file/), got \{other}")
  }

  // remove("file/") fails with BadResource and preserves file content
  match fs.remove("/work/file/") {
    Failure(SystemError(kind=BadResource, ..)) => ()
    other => fail("expected BadResource for remove(file/), got \{other}")
  }
  assert_eq(parity_ok_pf(fs.read_file_string("/work/file")), "content")

  // stat("file/child") and write_file("file/child") return BadResource
  match fs.stat("/work/file/child") {
    Failure(SystemError(kind=BadResource, ..)) => ()
    other => fail("expected BadResource for stat(file/child), got \{other}")
  }
  match fs.write_file_string("/work/file/child", "x") {
    Failure(SystemError(kind=BadResource, ..)) => ()
    other =>
      fail("expected BadResource for write_file(file/child), got \{other}")
  }
  assert_eq(parity_ok_pf(fs.read_file_string("/work/file")), "content")

  // remove("dir/", recursive=true) succeeds
  let _ = parity_ok_pf(fs.remove("/work/dir/", recursive=true))
  assert_eq(parity_ok_pf(fs.exists("/work/dir")), false)
}

///|
async test "Platform/Effect FileSystem::memory write_file RPlus non-truncating offset-0 overwrite & empty data honors flag" {
  let fs = @Platform.FileSystem::memory()
  let _ = parity_ok_pf(fs.write_file_string("/tmp/rplus.txt", "abcdef"))
  let _ = parity_ok_pf(fs.write_file_string("/tmp/rplus.txt", "xy", flag=RPlus))
  assert_eq(parity_ok_pf(fs.read_file_string("/tmp/rplus.txt")), "xycdef")

  // Empty data with W truncates; empty data with RPlus preserves content
  let _ = parity_ok_pf(fs.write_file_string("/tmp/rplus.txt", "abc"))
  let _ = parity_ok_pf(fs.write_file_string("/tmp/rplus.txt", "", flag=RPlus))
  assert_eq(parity_ok_pf(fs.read_file_string("/tmp/rplus.txt")), "abc")
  let _ = parity_ok_pf(fs.write_file_string("/tmp/rplus.txt", ""))
  assert_eq(parity_ok_pf(fs.read_file_string("/tmp/rplus.txt")), "")
}

///|
async test "Platform/Effect FileSystem::memory write_file rejects read-only flag R without modifying file" {
  let fs = @Platform.FileSystem::memory()
  let _ = parity_ok_pf(fs.write_file_string("/tmp/ro.txt", "original"))
  match fs.write_file_string("/tmp/ro.txt", "mutated", flag=R) {
    Failure(
      SystemError(
        kind=PermissionDenied,
        method_name="write_file",
        path_or_descriptor=Some("/tmp/ro.txt"),
        ..
      ),
    ) => ()
    other =>
      fail("expected PermissionDenied SystemError for flag=R, got \{other}")
  }
  assert_eq(parity_ok_pf(fs.read_file_string("/tmp/ro.txt")), "original")
}

///|
async test "Platform/Effect FileSystem::memory copy overwrite=false fails with AlreadyExists & preserves destination" {
  let fs = @Platform.FileSystem::memory()
  let _ = parity_ok_pf(fs.write_file_string("/tmp/src.txt", "source"))
  let _ = parity_ok_pf(fs.write_file_string("/tmp/dst.txt", "destination"))

  match fs.copy("/tmp/src.txt", "/tmp/dst.txt", overwrite=false) {
    Failure(
      SystemError(
        kind=AlreadyExists,
        method_name="copy",
        path_or_descriptor=Some("/tmp/src.txt"),
        ..
      ),
    ) => ()
    other =>
      fail("expected AlreadyExists on copy overwrite=false, got \{other}")
  }
  assert_eq(parity_ok_pf(fs.read_file_string("/tmp/src.txt")), "source")
  assert_eq(parity_ok_pf(fs.read_file_string("/tmp/dst.txt")), "destination")

  // overwrite=true replaces destination
  let _ = parity_ok_pf(fs.copy("/tmp/src.txt", "/tmp/dst.txt", overwrite=true))
  assert_eq(parity_ok_pf(fs.read_file_string("/tmp/dst.txt")), "source")
}

///|
async test "Platform/Effect FileSystem::memory open no_follow rejects symlinks with BadResource while opening regular files" {
  let fs = @Platform.FileSystem::memory()
  let _ = parity_ok_pf(fs.write_file_string("/tmp/target.txt", "target"))
  let _ = parity_ok_pf(fs.symlink("/tmp/target.txt", "/tmp/link.txt"))

  let (res, _) = @Async.with_async_scope(Sequential, 2000, scope => {
    // Opening a regular file with no_follow=true succeeds
    guard fs.open("/tmp/target.txt", scope, no_follow=true) is Success(f) else {
      return (
        Success(false) : @Concurrent.Outcome[Bool, @Platform.PlatformError])
    }
    guard f.read_alloc(10) is Success(Some(bytes)) else {
      return Success(false)
    }
    guard @utf8.decode_lossy(bytes[:]) == "target" else {
      return Success(false)
    }
    // Opening a symlink with no_follow=true fails with BadResource
    match fs.open("/tmp/link.txt", scope, no_follow=true) {
      Failure(SystemError(kind=BadResource, method_name="open", ..)) =>
        Success(true)
      _ => Success(false)
    }
  })
  assert_eq(res, @Concurrent.Outcome::Success(true))
}

///|
async test "Platform/Effect FileSystem::memory open flags matrix (R, RPlus, W, WX, WPlus, WXPlus, A, AX, APlus, AXPlus)" {
  let fs = @Platform.FileSystem::memory()
  let cases : Array[(@Platform.OpenFlag, String?, Bool, Bool, Bool, String)] = [
    (R, Some("seed"), false, true, false, "seed"),
    (RPlus, Some("seed"), false, true, true, "xeed"),
    (W, Some(""), true, false, true, "x"),
    (WX, None, true, false, true, "x"),
    (WPlus, Some(""), true, true, true, "x"),
    (WXPlus, None, true, true, true, "x"),
    (A, Some("seed"), true, false, true, "seedx"),
    (AX, None, true, false, true, "x"),
    (APlus, Some("seed"), true, true, true, "seedx"),
    (AXPlus, None, true, true, true, "x"),
  ]
  for idx = 0; idx < cases.length(); idx = idx + 1 {
    let (flag, initial, creates, readable, writable, expected) = cases[idx]
    let dir = "/tmp/flag_case_\{idx}"
    let _ = parity_ok_pf(fs.make_directory(dir, recursive=true))
    let existing = dir + "/existing"
    let missing = dir + "/missing"
    let _ = parity_ok_pf(fs.write_file_string(existing, "seed"))
    let (ok, _) = @Async.with_async_scope(Sequential, 2000, scope => {
      if initial is None {
        guard fs.open(existing, scope, flag~)
          is Failure(SystemError(kind=AlreadyExists, ..)) else {
          return (
            Success(false) : @Concurrent.Outcome[Bool, @Platform.PlatformError])
        }
      }
      if !creates {
        guard fs.open(missing, scope, flag~)
          is Failure(SystemError(kind=NotFound, ..)) else {
          return Success(false)
        }
      }
      let target = if initial is None { missing } else { existing }
      let file = match fs.open(target, scope, flag~) {
        Success(h) => h
        _ => return Success(false)
      }
      let want_init = initial.unwrap_or("")
      guard fs.read_file_string(target) is Success(cur) && cur == want_init else {
        return Success(false)
      }
      let w_ok = file.write_all(b"x"[:]) is Success(_)
      guard w_ok == writable else { return Success(false) }
      guard fs.read_file_string(target) is Success(after) && after == expected else {
        return Success(false)
      }
      guard file.seek(0L, Start) is Success(0L) else { return Success(false) }
      let r_ok = file.read_alloc(1) is Success(_)
      Success(r_ok == readable)
    })
    assert_eq(ok, @Concurrent.Outcome::Success(true))
  }
}

///|
async test "Platform/Effect FileSystem::memory remove recursive/force, rename with trailing slashes, & symlink loop detection" {
  let fs = @Platform.FileSystem::memory()
  let _ = parity_ok_pf(fs.make_directory("/tmp/rn/source", recursive=true))
  let _ = parity_ok_pf(
    fs.write_file_string("/tmp/rn/source/file.txt", "content"),
  )
  let _ = parity_ok_pf(fs.write_file_string("/tmp/rn/existing.txt", "old"))

  // Rename directories with trailing slashes & replace existing file
  let _ = parity_ok_pf(fs.rename("/tmp/rn/source/", "/tmp/rn/moved/"))
  let _ = parity_ok_pf(
    fs.rename("/tmp/rn/moved/file.txt", "/tmp/rn/existing.txt"),
  )
  assert_eq(parity_ok_pf(fs.exists("/tmp/rn/source")), false)
  assert_eq(
    parity_ok_pf(fs.read_file_string("/tmp/rn/existing.txt")),
    "content",
  )

  // Remove missing with force=true succeeds, without force fails with NotFound
  assert_true(
    fs.remove("/tmp/rn/missing") is Failure(SystemError(kind=NotFound, ..)),
  )
  let _ = parity_ok_pf(fs.remove("/tmp/rn/missing", force=true))

  // Symlink loop fails with BadResource
  let _ = parity_ok_pf(fs.symlink("loop-b", "/tmp/rn/loop-a"))
  let _ = parity_ok_pf(fs.symlink("loop-a", "/tmp/rn/loop-b"))
  assert_true(
    fs.real_path("/tmp/rn/loop-a") is Failure(SystemError(kind=BadResource, ..)),
  )
}

///|
async test "Platform/Effect FileSystem::memory zero-fill on truncate/write-past-end, utimes, & copy preserve_timestamps" {
  let fs = @Platform.FileSystem::memory()
  let _ = parity_ok_pf(fs.write_file_string("/tmp/zf.bin", "abc"))
  let _ = parity_ok_pf(fs.truncate("/tmp/zf.bin", length=4L))
  assert_eq(
    parity_ok_pf(fs.read_file("/tmp/zf.bin")),
    Bytes::from_array([b'a', b'b', b'c', b'\x00']),
  )

  let (res, _) = @Async.with_async_scope(Sequential, 2000, scope => {
    let f = match fs.open("/tmp/zf.bin", scope, flag=RPlus) {
      Success(h) => h
      other => return other.map(_ => ())
    }
    let _ = f.seek(6L, Start)
    f.write_all(Bytes::from_array([b'\x2a'])[:])
  })
  assert_eq(res, @Concurrent.Outcome::Success(()))
  assert_eq(
    parity_ok_pf(fs.read_file("/tmp/zf.bin")),
    Bytes::from_array([b'a', b'b', b'c', b'\x00', b'\x00', b'\x00', b'\x2a']),
  )

  // utimes + copy(preserve_timestamps=true)
  let _ = parity_ok_pf(fs.utimes("/tmp/zf.bin", 1000000L, 2000000L))
  let _ = parity_ok_pf(
    fs.copy("/tmp/zf.bin", "/tmp/zf_copy.bin", preserve_timestamps=true),
  )
  let copied_info = parity_ok_pf(fs.stat("/tmp/zf_copy.bin"))
  assert_eq(copied_info.atime, Some(1000000L))
  assert_eq(copied_info.mtime, Some(2000000L))
}

///|
test "Platform/Effect ChildProcess cwd, env, and with_env propagate across ALL stages of Piped pipelines" {
  let pipeline = @Platform.ChildProcess::make("cat", args=["file"][:])
    .pipe_to(@Platform.ChildProcess::make("grep", args=["pattern"][:]))
    .pipe_to(@Platform.ChildProcess::make("wc", args=["-l"][:]))

  let updated = pipeline
    .cwd("/workspace")
    .env("TRACE", "1")
    .with_env([("MODE", "strict")][:], extend_env=false)

  match updated {
    Piped(Piped(Standard(s1), Standard(s2), _), Standard(s3), _) =>
      for stage in [s1, s2, s3] {
        assert_eq(stage.cwd, Some("/workspace"))
        assert_eq(stage.env.get("TRACE"), Some("1"))
        assert_eq(stage.env.get("MODE"), Some("strict"))
        assert_eq(stage.extend_env, false)
      }
    _ => fail("expected 3-stage Piped command")
  }
}

///|
test "Platform/Effect CommandLine::parse & template quote/escape parsing & Windows cmd.exe metacharacter quoting" {
  // Real quote/escape parsing
  assert_eq(
    @Platform.CommandLine::parse(
      "git commit -m 'fix: don'\\''t fail' \"a \\\"b\\\"\" ''",
    ),
    ["git", "commit", "-m", "fix: don't fail", "a \"b\"", ""],
  )
  assert_eq(@Platform.CommandLine::parse("echo hello\\ world foo\\\nbar"), [
    "echo", "hello world", "foobar",
  ])

  // Trailing unquoted backslash -> InvalidEscape
  let trailing_bs = try {
    let _ = @Platform.CommandLine::parse("echo hello\\")
    false
  } catch {
    @Platform.CommandLineError(reason=InvalidEscape, ..) => true
    _ => false
  }
  assert_true(trailing_bs)

  // Unterminated single or double quote -> UnterminatedQuote
  for bad_q in ["echo 'unterminated", "echo \"unterminated"] {
    let is_unterm = try {
      let _ = @Platform.CommandLine::parse(bad_q[:])
      false
    } catch {
      @Platform.CommandLineError(reason=UnterminatedQuote, ..) => true
      _ => false
    }
    assert_true(is_unterm)
  }

  // Shell operators / expansions / globs -> UnsupportedSyntax
  for bad_syn in ["echo a | cat", "echo $HOME", "ls *.txt", "FOO=bar env"] {
    let is_unsup = try {
      let _ = @Platform.CommandLine::parse(bad_syn[:])
      false
    } catch {
      @Platform.CommandLineError(reason=UnsupportedSyntax, ..) => true
      _ => false
    }
    assert_true(is_unsup)
  }

  // Template preserves Secret across concatenated word
  let secret = @Config.Redacted::make("hunter2")
  let templated = @Platform.CommandLine::template(
    ["psql \"--password=", "\""][:],
    [@Platform.CommandLineWord::Secret(secret)][:],
  )
  assert_eq(@Platform.CommandLine::display(templated[:]), "psql <redacted>")

  // Like Effect, the Windows format quotes only for the program's argument
  // parser (blanks and quotes); quote_cmd also caret-escapes cmd.exe metacharacters.
  assert_eq(@Platform.CommandLine::quote("a&b", format=Windows), "a&b")
  assert_eq(
    @Platform.CommandLine::quote("foo|bar>out", format=Windows),
    "foo|bar>out",
  )
  assert_eq(@Platform.CommandLine::quote("a b", format=Windows), "\"a b\"")
  assert_eq(@Platform.CommandLine::quote_cmd("a&b"), "^\"a^&b^\"")
  assert_eq(@Platform.CommandLine::quote_cmd("foo|bar"), "^\"foo^|bar^\"")
}

///|
async test "Platform/Effect Terminal::from_stdio reads lines incrementally from live streaming stdin without waiting for EOF" {
  let q : @State.Queue[Bytes, Unit] = @State.Queue::unbounded()
  let out_buf : Array[String] = []
  let stdio = @Platform.Stdio::make({
    args: () => [],
    stdin_is_terminal: () => true,
    stdout_is_terminal: () => true,
    stderr_is_terminal: () => false,
    stdin: () => {
      @Stream.Stream::from_pull((_scope, _group) => {
        @Stream.Pull::new(() => {
          match q.take().value_option() {
            Some(bytes) => Emit([bytes])
            None => End
          }
        })
      })
    },
    stdout: () => {
      @Stream.Sink::for_each(chunk => {
        out_buf.push(@utf8.decode_lossy(chunk[:]))
        Success(())
      })
    },
    stderr: () => @Stream.Sink::drain(),
  })
  let term = @Platform.Terminal::from_stdio(stdio)

  // Offer ONLY line 1 WITHOUT closing the queue (no EOF!)
  ignore(q.try_offer(b"line-1\n"))
  assert_eq(term.read_line(), @Concurrent.Outcome::Success("line-1"))

  // Offer line 2 split across two chunks, still without EOF!
  ignore(q.try_offer(b"line-"))
  ignore(q.try_offer(b"2\r\nline-3\n"))
  assert_eq(term.read_line(), @Concurrent.Outcome::Success("line-2"))
  assert_eq(term.read_line(), @Concurrent.Outcome::Success("line-3"))

  // Now close stdin and verify QuitError on EOF
  ignore(q.end())
  match term.read_line() {
    Failure(@Platform.QuitError(_)) => ()
    other => fail("expected QuitError on EOF, got \{other}")
  }
}
