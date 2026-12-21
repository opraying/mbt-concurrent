///|
async test "Stdio memory: chunk-split UTF-8, CRLF lines, invalid UTF-8, sinks, and clear" {
  // A multi-byte character split across chunks and CRLF line endings
  let (stdio, handle) = @Platform.Stdio::memory(
    stdin_chunks=[b"caf\xc3", b"\xa9\r\nline two\r", b"\nlast"][:],
  )
  assert_eq(
    stdio.stdin_lines().run_collect(),
    Success(["café", "line two", "last"]),
  )
  // Each call to stdin() replays the canned chunks
  assert_eq(
    stdio.stdin_string().run_collect().map(parts => parts.join("")),
    Success("café\r\nline two\r\nlast"),
  )
  // Invalid UTF-8 is replaced with U+FFFD, like Effect Stream.decodeText
  // (Stream::decode_utf8 no longer fails through on_invalid)
  let (bad, _) = @Platform.Stdio::memory(stdin_chunks=[b"ok\xff\n"][:])
  assert_eq(bad.stdin_lines().run_collect(), Success(["ok\u{FFFD}"]))
  // String sinks encode UTF-8; byte sinks pass raw bytes through
  let words : Array[String] = ["héllo ", "wörld"]
  assert_eq(
    @Stream.Stream::from_view(words[:]).run(stdio.stdout_string()),
    Success(()),
  )
  let raw : Array[Bytes] = [b"\x00\xff"]
  assert_eq(@Stream.Stream::from_view(raw[:]).run(stdio.stderr()), Success(()))
  assert_eq(handle.stdout_string(), "héllo wörld")
  assert_eq(handle.stderr_bytes(), b"\x00\xff")
  assert_eq(stdio.write_stderr("✓"), Success(()))
  assert_eq(handle.stderr_bytes(), b"\x00\xff\xe2\x9c\x93")
  handle.clear()
  assert_eq(handle.stdout_string(), "")
  assert_eq(handle.stderr_bytes(), b"")
  // Terminal flags and args are reported as configured
  let (tty, _) = @Platform.Stdio::memory(
    args=["prog", "--x"][:],
    stdin_is_terminal=true,
    stderr_is_terminal=true,
  )
  assert_eq(tty.args(), Success(["prog", "--x"]))
  assert_eq(tty.stdin_is_terminal(), Success(true))
  assert_eq(tty.stdout_is_terminal(), Success(false))
  assert_eq(tty.stderr_is_terminal(), Success(true))
}

///|
async test "Stdio layer_test resolves from a Layer context" {
  let scope = @Async.AsyncScope::new()
  defer @async.protect_from_cancel(() => {
    ignore(scope.close_sequential(Succeeded, 1000))
  })
  let layer : @Layer.Layer[Unit] = @Platform.Stdio::layer_test(args=["a"][:])
  let ctx = match layer.build_scoped(scope) {
    ExitSuccess(c) => c
    ExitFailure(cause) => fail("layer build failed: \{cause}")
  }
  match ctx.get(@Platform.Stdio::tag()) {
    Some(s) => assert_eq(s.args(), Success(["a"]))
    None => fail("Stdio missing from layer context")
  }
}

///|
async test "Terminal::from_stdio: incremental lines, sticky end of input, and display" {
  let (stdio, handle) = @Platform.Stdio::memory(
    stdin_chunks=[b"one\ntwo\nthr", b"ee\n"][:],
  )
  let term = @Platform.Terminal::from_stdio(stdio, columns=100, rows=30)
  assert_eq(term.columns(), Success(100))
  assert_eq(term.rows(), Success(30))
  assert_eq(term.read_line(), Success("one"))
  assert_eq(term.read_line(), Success("two"))
  assert_eq(term.read_line(), Success("three"))
  for _ in 0..<2 {
    match term.read_line() {
      Failure(q) => assert_eq(q.message(), "end of input")
      other => fail("expected QuitError at end of input, got \{other}")
    }
  }
  assert_eq(term.display("shown"), Success(()))
  assert_eq(handle.stdout_string(), "shown")
}

///|
async test "Terminal memory: size and read_input queues, displayed chunks, and clear" {
  let key = (name : String) => @Platform.TerminalKey::{
    name,
    ctrl: false,
    meta: false,
    shift: false,
  }
  let inputs : Array[@Platform.UserInput] = [
    { input: Some("y"), key: key("y"), },
    { input: None, key: key("return"), },
  ]
  let (term, handle) = @Platform.Terminal::memory(
    inputs=inputs[:],
    columns=40,
    rows=10,
  )
  let (out, _) = @Async.with_async_scope(Sequential, 1000, scope => {
    let sizes = match term.size(scope) {
      Success(q) => q
      other => return other.map(_ => (0, 0))
    }
    let events = match term.read_input(scope) {
      Success(q) => q
      other => return other.map(_ => (0, 0))
    }
    let first_size = match sizes.take() {
      Value(s) => s.columns * 1000 + s.rows
      _ => -1
    }
    let mut n = 0
    while events.take() is Value(_) {
      n += 1
    }
    Success((first_size, n))
  })
  assert_eq(out, Success((40010, 2)))
  ignore(term.display("a"))
  ignore(term.display("b"))
  assert_eq(handle.displayed(), ["a", "b"])
  assert_eq(handle.output(), "ab")
  handle.clear()
  assert_eq(handle.output(), "")
  match term.read_line() {
    Failure(_) => ()
    other => fail("expected QuitError with no canned lines, got \{other}")
  }
}

///|
fn stt_queue_stdio(q : @State.Queue[Bytes, Unit]) -> @Platform.Stdio {
  @Platform.Stdio::make({
    args: () => [],
    stdin_is_terminal: () => true,
    stdout_is_terminal: () => false,
    stderr_is_terminal: () => false,
    stdin: () => {
      @Stream.Stream::from_pull((_scope, _group) => {
        @Stream.Pull::new(() => {
          match q.take().value_option() {
            Some(bytes) => Emit([bytes])
            // a take interrupted by cancellation is not the end of the queue
            None if @async.is_being_cancelled() =>
              Halt(@Concurrent.Cause::interrupt(UserRequested("cancelled")))
            None => End
          }
        })
      })
    },
    stdout: () => @Stream.Sink::drain(),
    stderr: () => @Stream.Sink::drain(),
  })
}

///|
async test "Terminal::from_stdio: a cancelled read_line does not end the input" {
  let q : @State.Queue[Bytes, Unit] = @State.Queue::unbounded()
  let term = @Platform.Terminal::from_stdio(stt_queue_stdio(q))
  ignore(q.try_offer(b"first\n"))
  assert_eq(term.read_line(), Success("first"))
  // regression: a read_line cancelled while blocked latched end of input and
  // closed the stream, so every later read failed with QuitError
  let cancelled = @async.with_timeout_opt(20, () => term.read_line())
  // cancellation propagates as Interrupted, never as a QuitError
  assert_true(
    cancelled is (None | Some(Interrupted(_))),
    msg=@debug.to_string(cancelled),
  )
  // a partial line read before a cancellation is kept
  ignore(q.try_offer(b"sec"))
  let cancelled2 = @async.with_timeout_opt(20, () => term.read_line())
  assert_true(
    cancelled2 is (None | Some(Interrupted(_))),
    msg=@debug.to_string(cancelled2),
  )
  ignore(q.try_offer(b"ond\r"))
  assert_eq(term.read_line(), Success("second"))
  // the \n completing a \r\n split across chunks is not an empty line
  ignore(q.try_offer(b"\nthird\n"))
  // cancelled before reading: buffered lines stay buffered
  assert_eq(
    @async.with_timeout_opt(20, () => term.read_line()),
    Some(Success("third")),
  )
  ignore(q.end())
  match term.read_line() {
    Failure(q) => assert_eq(q.message(), "end of input")
    other => fail("expected QuitError at end of input, got \{other}")
  }
}

///|
async test "Terminal::from_stdio: concurrent read_line calls each get a distinct line" {
  let q : @State.Queue[Bytes, Unit] = @State.Queue::unbounded()
  let term = @Platform.Terminal::from_stdio(stt_queue_stdio(q))
  let got : Array[String] = []
  @async.with_task_group(group => {
    for _ in 0..<3 {
      group.spawn_bg(() => {
        match term.read_line() {
          Success(line) => got.push(line)
          other => got.push("error: \{other}")
        }
      })
    }
    @async.sleep(10)
    ignore(q.try_offer(b"a\nb\n"))
    ignore(q.try_offer(b"c\n"))
  })
  got.sort()
  assert_eq(got, ["a", "b", "c"])
}

///|
async test "Terminal::from_stdio: CR line breaks, trailing line, multi-byte text and invalid UTF-8" {
  let (stdio, _) = @Platform.Stdio::memory(
    stdin_chunks=[b"a\rb\r", b"\nc\xe2\x82", b"\xac\n\ntail"][:],
  )
  let term = @Platform.Terminal::from_stdio(stdio)
  let got : Array[String] = []
  for _ in 0..<5 {
    match term.read_line() {
      Success(line) => got.push(line)
      _ => got.push("<eof>")
    }
  }
  // matches Stdio::stdin_lines on the same input
  let (stdio2, _) = @Platform.Stdio::memory(
    stdin_chunks=[b"a\rb\r", b"\nc\xe2\x82", b"\xac\n\ntail"][:],
  )
  let lines = match stdio2.stdin_lines().run_collect() {
    Success(ls) => ls
    other => fail("stdin_lines: \{other.map(_ => ())}")
  }
  assert_eq(got, ["a", "b", "c\u{20AC}", "", "tail"])
  assert_eq(lines, got)
  let (bad, _) = @Platform.Stdio::memory(
    stdin_chunks=[b"\xef\xbb\xbfok\n\xff\n\xe2\x82tail"][:],
  )
  let bad_term = @Platform.Terminal::from_stdio(bad)
  let bad_got : Array[String] = []
  for _ in 0..<3 {
    match bad_term.read_line() {
      Success(line) => bad_got.push(line)
      other => fail("expected lossy UTF-8 line, got \{other}")
    }
  }
  let (bad2, _) = @Platform.Stdio::memory(
    stdin_chunks=[b"\xef\xbb\xbfok\n\xff\n\xe2\x82tail"][:],
  )
  let bad_lines = match bad2.stdin_lines().run_collect() {
    Success(ls) => ls
    other => fail("stdin_lines: \{other.map(_ => ())}")
  }
  assert_eq(bad_got, ["ok", "\u{FFFD}", "\u{FFFD}tail"])
  assert_eq(bad_lines, bad_got)
}

///|
async test "Terminal::read_line: cancellation propagates even when the backend turns it into a QuitError" {
  // Mirrors the live and from_stdio backends: a blocking read that notices the
  // cancellation and reports it as a QuitError.
  let held = @async.Mutex::Mutex()
  held.acquire()
  let term = @Platform.Terminal::make({
    columns: () => 80,
    rows: () => 24,
    size: _ => @State.Queue::unbounded().as_dequeue(),
    read_input: _ => @State.Queue::unbounded().as_dequeue(),
    read_line: () => {
      held.acquire()
      if @async.is_being_cancelled() {
        return Err(@Platform.QuitError("interrupted"))
      }
      Ok("never")
    },
    display: _ => (),
  })
  let seen : Ref[@Concurrent.Outcome[String, @Platform.QuitError]?] = Ref(None)
  ignore(
    @async.with_timeout_opt(20, () => {
      let r = term.read_line()
      seen.val = Some(r)
    }),
  )
  // the cancelled read surfaces as Interrupted, never as Failure(QuitError(_))
  assert_true(seen.val is Some(Interrupted(_)), msg=@debug.to_string(seen.val))
  // a real end of input is still a QuitError
  let (eof, _) = @Platform.Terminal::memory()
  assert_true(eof.read_line() is Failure(_))
}

///|
async test "Terminal::from_stdio: BOM only stripped on first line, empty chunks, truncated UTF-8 at EOF" {
  let chunks : Array[Bytes] = [
    b"\xef\xbb", b"\xbfline1\r", b"", b"\n\xef\xbb\xbfline2\n", b"\xf0\x9f\x98",
  ]
  let (stdio1, _) = @Platform.Stdio::memory(stdin_chunks=chunks[:])
  let term = @Platform.Terminal::from_stdio(stdio1)
  let got : Array[String] = []
  for _ in 0..<3 {
    match term.read_line() {
      Success(line) => got.push(line)
      other => fail("expected line, got \{other}")
    }
  }
  assert_true(term.read_line() is Failure(_))
  let (stdio2, _) = @Platform.Stdio::memory(stdin_chunks=chunks[:])
  let lines = match stdio2.stdin_lines().run_collect() {
    Success(ls) => ls
    other => fail("stdin_lines: \{other.map(_ => ())}")
  }
  assert_eq(got, ["line1", "\u{FEFF}line2", "\u{FFFD}"])
  assert_eq(lines, got)
}

///|
test "Platform Path edge cases: normalize, join, relative, extname, dirname, basename" {
  let path = @Platform.Path::posix()
  assert_eq(path.normalize("/a/b/../c//./d/"), "/a/c/d/")
  assert_eq(path.normalize(""), ".")
  assert_eq(path.join(["/a", "b", "..", "c.tar.gz"][:]), "/a/c.tar.gz")
  assert_eq(path.dirname("/a/b/c.txt"), "/a/b")
  assert_eq(path.basename("/a/b/c.txt"), "c.txt")
  assert_eq(path.basename("/a/b/c.txt", suffix=".txt"), "c")
  assert_eq(path.extname("archive.tar.gz"), ".gz")
  assert_eq(path.extname(".hidden"), "")
  assert_eq(path.relative("/a/b/c", "/a/d/e"), "../../d/e")
  assert_eq(path.relative("/a/b", "/a/b"), "")
}

///|
async test "Platform FileSystem::memory edge cases: nested dirs, rename, copy, remove, errors" {
  let fs = @Platform.FileSystem::memory()
  assert_eq(fs.make_directory("/work/sub/deep", recursive=true), Success(()))
  assert_eq(fs.write_file_string("/work/sub/deep/a.txt", "hello"), Success(()))
  assert_eq(fs.read_file_string("/work/sub/deep/a.txt"), Success("hello"))
  assert_eq(
    fs.copy("/work/sub/deep/a.txt", "/work/sub/deep/b.txt"),
    Success(()),
  )
  assert_eq(fs.read_file_string("/work/sub/deep/b.txt"), Success("hello"))
  assert_eq(fs.rename("/work/sub/deep/b.txt", "/work/sub/c.txt"), Success(()))
  assert_eq(fs.exists("/work/sub/deep/b.txt"), Success(false))
  assert_eq(fs.read_file_string("/work/sub/c.txt"), Success("hello"))
  match fs.read_file_string("/work/missing.txt") {
    Failure(e) => assert_true(e.is_not_found())
    other => fail("expected NotFound, got \{other}")
  }
  assert_eq(fs.remove("/work", recursive=true), Success(()))
  assert_eq(fs.exists("/work"), Success(false))
}
