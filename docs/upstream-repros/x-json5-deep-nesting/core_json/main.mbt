///|
/// For comparison: moonbitlang/core/json @json.parse on the same inputs.
fn main {
  for depth in [1000, 10000, 100000, 1000000] {
    let input = String::make(depth, '[') + String::make(depth, ']')
    let r = try {
      ignore(@json.parse(input))
      "ok"
    } catch {
      e => "raised \{e}"
    }
    println("core json depth \{depth}: \{r}")
  }
}
