///|
async fn cvc_errors(
  param : @Cli.Param[Array[String]],
  args : Array[String],
) -> Array[@Cli.CliError] {
  let (stdio, _) = @Platform.Stdio::memory()
  let ctx = @Layer.Context::make(@Platform.Stdio::tag(), stdio)
  let cmd = @Cli.Command::make("tool", param, handler=(_, _) => {
    @Concurrent.Outcome::Success(())
  })
  match cmd.run_with_args(args[:], version="1.0.0", context=ctx) {
    Failure(ShowHelp(errors~, ..)) => errors
    other => fail("expected ShowHelp, got \{other}")
  }
}

///|
async test "variadic count errors are InvalidValue like Effect (flags and arguments)" {
  // flag below the minimum
  let least = cvc_errors(@Cli.Flag::string("tag").at_least(2).as_param(), [
    "--tag", "a",
  ])
  assert_eq(least, [
    @Cli.CliError::invalid_value(
      option="tag",
      value="1 occurrences",
      expected="at least 2 values",
      kind=Flag,
    ),
  ])
  assert_eq(
    least[0].message(),
    "Invalid value for flag --tag: \"1 occurrences\". Expected: at least 2 values",
  )
  // flag above the maximum, singular expectation
  let most = cvc_errors(@Cli.Flag::string("tag").between(0, 1).as_param(), [
    "--tag", "a", "--tag", "b",
  ])
  assert_eq(most, [
    @Cli.CliError::invalid_value(
      option="tag",
      value="2 occurrences",
      expected="at most 1 value",
      kind=Flag,
    ),
  ])
  // no operand at all is still MissingArgument
  assert_eq(
    cvc_errors(@Cli.Argument::string("file").at_least(1).as_param(), []),
    [@Cli.CliError::MissingArgument(argument="file")],
  )
  // argument below the minimum
  let args = cvc_errors(@Cli.Argument::string("file").at_least(2).as_param(), [
    "a",
  ])
  assert_eq(args, [
    @Cli.CliError::invalid_value(
      option="file",
      value="1 values",
      expected="at least 2 values",
      kind=Argument,
    ),
  ])
  assert_eq(
    args[0].message(),
    "Invalid value for argument <file>: \"1 values\". Expected: at least 2 values",
  )
}
