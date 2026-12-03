// Effect 4.2.0: Prompt.list honours an explicit empty delimiter.

///|
async test "Prompt::list with an empty delimiter splits into characters" {
  let (t, _) = @Platform.Terminal::memory(lines=["a b c"][:])
  assert_eq(
    @Cli.Prompt::list("Letters", delimiter="").run(t),
    Success(["a", "b", "c"]),
  )
}
