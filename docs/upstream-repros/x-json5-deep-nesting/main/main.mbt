///|
/// moonbitlang/x/json5::parse has no nesting limit: it recurses once per
/// "[" and overflows the stack on deep input instead of raising a ParseError.
/// Usage: main <depth>   (one depth per process, because a native stack
/// overflow kills the process before stdout is flushed)
fn main {
  let args = @env.args()
  let depth = if args.length() > 1 {
    @string.parse_int(args[args.length() - 1]) catch {
      _ => 1000
    }
  } else {
    1000
  }
  let input = String::make(depth, '[') + String::make(depth, ']')
  let r = try {
    ignore(@json5.parse(input))
    "ok"
  } catch {
    e => "raised \{e}"
  }
  println("json5 depth \{depth}: \{r}")
}
