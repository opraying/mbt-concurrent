///|
async test "Prompt::custom sees the run environment; a raising prompt is a Defect" {
  let fs = @Platform.FileSystem::memory()
  let (term, handle) = @Platform.Terminal::memory(lines=["x"][:])
  let seen = @Cli.Prompt::custom(env => {
    ignore(env.terminal.display("custom> "))
    Success((env.theme.prefix, env.file_system is Some(_), env.path is None))
  })
  assert_eq(
    seen.run(term, theme=@Cli.Prompt::make_theme(prefix="$"), file_system=fs),
    Success(("$", true, true)),
  )
  assert_eq(handle.output(), "custom> ")
  let raising : @Cli.Prompt[Int32] = @Cli.Prompt::custom(_ => fail("boom"))
  match raising.run(term) {
    Defect(d) => {
      assert_true(d.message.contains("boom"))
      assert_eq(d.location, "Prompt.run")
    }
    other => fail("expected Defect, got \{other}")
  }
}

///|
async test "Prompt::run: cancellation yields Interrupted, never a value" {
  let (term, _) = @Platform.Terminal::memory(lines=[][:])
  let blocked = @Cli.Prompt::custom(_ => {
    @async.sleep(10000)
    Success(1)
  })
  let out = @async.with_timeout_opt(20, () => blocked.run(term))
  assert_true(out is (None | Some(Interrupted(_))), msg=@debug.to_string(out))
}

///|
async test "Prompt::confirm and toggle: labels, defaults, retries and end of input" {
  let (t1, h1) = @Platform.Terminal::memory(
    lines=["N", "y", "maybe", "", "on"][:],
  )
  let confirm = @Cli.Prompt::confirm("Go?", initial=true)
  assert_eq(confirm.run(t1), Success(false))
  assert_eq(confirm.run(t1), Success(true))
  // an unrecognised answer retries; an empty line takes the default
  assert_eq(confirm.run(t1), Success(true))
  assert_true(h1.output().contains("Go?"))
  let toggle = @Cli.Prompt::toggle("Mode", active="on", inactive="off")
  assert_eq(toggle.run(t1), Success(true))
  match toggle.run(t1) {
    Failure(@Platform.QuitError(_)) => ()
    other => fail("expected QuitError at end of input, got \{other}")
  }
}

///|
async test "Prompt numbers: defaults on empty input and bound retries" {
  let (t, h) = @Platform.Terminal::memory(
    lines=["", "0", "11", "7", "nan", "1e3", "0.5"][:],
  )
  assert_eq(@Cli.Prompt::integer("N", default=4).run(t), Success(4))
  assert_eq(@Cli.Prompt::integer("N", min=1, max=10).run(t), Success(7))
  assert_true(h.output().contains("Error"))
  assert_eq(@Cli.Prompt::float("F", min=0.0, max=1.0).run(t), Success(0.5))
}

///|
async test "Prompt select and multi_select: default index, bounds, and max" {
  let choices = [
    @Cli.PromptChoice::make("Alpha", 1),
    @Cli.PromptChoice::make("Beta", 2),
    @Cli.PromptChoice::make("Gamma", 3),
  ]
  let (t, h) = @Platform.Terminal::memory(
    lines=["", "9", "beta", "1,2,3", "3,1"][:],
  )
  assert_eq(
    @Cli.Prompt::select("Pick", choices[:], default_index=2).run(t),
    Success(3),
  )
  // an out-of-range index retries
  assert_eq(@Cli.Prompt::select("Pick", choices[:]).run(t), Success(2))
  // more than max selections retries; the result is in choice order
  assert_eq(
    @Cli.Prompt::multi_select("Many", choices[:], max=2).run(t),
    Success([1, 3]),
  )
  assert_true(h.output().contains("Gamma"))
}

///|
async test "Prompt list, date, hidden and file" {
  let fs = @Platform.FileSystem::memory()
  ignore(fs.write_file_string("/exists.txt", "x"))
  let (t, h) = @Platform.Terminal::memory(
    lines=[
        " a ; b;;c ", "", "2024-13-01", "2024-02-29", "", "  ", "/missing", "/exists.txt",
        "token",
      ][:],
  )
  assert_eq(
    @Cli.Prompt::list("Items", delimiter=";").run(t),
    Success(["a", "b", "c"]),
  )
  assert_eq(@Cli.Prompt::list("Items").run(t), Success([]))
  assert_eq(@Cli.Prompt::date("When").run(t), Success("2024-02-29"))
  assert_true(h.output().contains("Expected ISO date"))
  assert_eq(
    @Cli.Prompt::date("When", default="2000-01-01").run(t),
    Success("2000-01-01"),
  )
  assert_eq(
    @Cli.Prompt::file("Path", must_exist=true).run(t, file_system=fs),
    Success("/exists.txt"),
  )
  assert_true(h.output().contains("path cannot be empty"))
  assert_true(h.output().contains("path does not exist: /missing"))
  match @Cli.Prompt::hidden("Secret").run(t) {
    Success(secret) => {
      assert_eq(secret.value(), "token")
      assert_false(h.output().contains("token"))
    }
    other => fail("expected hidden value, got \{other.map(_ => ())}")
  }
}
