///|
async test "Cli 4.2.0: Prompt::list preserves empty string delimiter (fff554df)" {
  let tt = @Platform.TestTerminal::make()
  tt.input_text("hello\n")
  let res = @Cli.Prompt::list("Letters", delimiter="").run(tt.terminal())
  assert_eq(res, Success(["h", "e", "l", "l", "o"]))
}
