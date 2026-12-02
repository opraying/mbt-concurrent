///|
test "Wave4 ChildProcess::fd_name and parse_fd_name round-trip additional descriptors" {
  assert_eq(@Platform.ChildProcess::fd_name(3), "fd3")
  assert_eq(@Platform.ChildProcess::fd_name(12), "fd12")
  assert_eq(@Platform.ChildProcess::parse_fd_name("fd3"), Some(3))
  assert_eq(@Platform.ChildProcess::parse_fd_name("fd42"), Some(42))
  assert_eq(@Platform.ChildProcess::parse_fd_name("fd1024"), Some(1024))
  assert_eq(
    @Platform.ChildProcess::parse_fd_name(@Platform.ChildProcess::fd_name(7)[:]),
    Some(7),
  )
}

///|
test "Wave4 ChildProcess::parse_fd_name rejects fd0..fd2 and malformed names" {
  for
    bad in [
      "", "fd", "fd0", "fd1", "fd2", "fd-1", "fd3a", "FD3", " fd3", "fd3 ", "3",
      "fd999999999999",
    ] {
    assert_eq(@Platform.ChildProcess::parse_fd_name(bad[:]), None)
  }
}

///|
test "Wave4 Runtime::{error_exit_code, error_reported} canonical markers" {
  assert_eq(
    @Platform.Runtime::error_exit_code(),
    "~effect/Runtime/errorExitCode",
  )
  assert_eq(
    @Platform.Runtime::error_reported(),
    "~effect/Runtime/errorReported",
  )
}

///|
test "Wave4 Runtime::get_error_reported inspects exit state and custom predicates" {
  let ok : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::succeed(1)
  assert_false(@Platform.Runtime::get_error_reported(ok))

  let interrupted : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::interrupt(
    Shutdown("stop"),
  )
  assert_false(@Platform.Runtime::get_error_reported(interrupted))

  let failed : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::fail("boom")
  assert_true(@Platform.Runtime::get_error_reported(failed))
  assert_false(
    @Platform.Runtime::get_error_reported(failed, error_reported=e => {
      e != "boom"
    }),
  )
  assert_true(
    @Platform.Runtime::get_error_reported(failed, error_reported=e => {
      e == "boom"
    }),
  )

  let died : @Concurrent.Exit[Int32, String] = @Concurrent.Exit::die({
    message: "panic",
    location: "test",
  })
  assert_true(
    @Platform.Runtime::get_error_reported(died, error_reported=_ => false),
  )
}

///|
test "Wave4 CommandLine::template interpolates plain and secret words safely" {
  let secret = @Config.Redacted::make("super-secret")
  let words = @Platform.CommandLine::template(
    ["curl -H ", " ", ""][:],
    [
      @Platform.CommandLineWord::Secret(secret),
      @Platform.CommandLineWord::Plain("https://example.com"),
    ][:],
  )
  assert_eq(words.length(), 4)
  assert_eq(words[0], @Platform.CommandLineWord::Plain("curl"))
  assert_eq(words[1], @Platform.CommandLineWord::Plain("-H"))
  assert_eq(words[2], @Platform.CommandLineWord::Secret(secret))
  assert_eq(words[3], @Platform.CommandLineWord::Plain("https://example.com"))
  let shown = @Platform.CommandLine::display(words[:])
  assert_false(shown.contains("super-secret"))
  assert_true(shown.contains("<redacted>"))
}
