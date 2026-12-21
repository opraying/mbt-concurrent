///|
/// Whether `text` contains JSON nesting deeper than `max_depth`
/// (brackets outside strings only; malformed input still fails in
/// `@json.parse`). RC `@json.parse` no longer accepts a depth limit,
/// so Schema's JSON entry points enforce their bound here instead.
fn json_nesting_exceeds(text : String, max_depth : Int32) -> Bool {
  let mut depth = 0
  let mut in_string = false
  let mut escaped = false
  for ch in text {
    if in_string {
      if escaped {
        escaped = false
      } else if ch == '\\' {
        escaped = true
      } else if ch == '"' {
        in_string = false
      }
    } else if ch == '"' {
      in_string = true
    } else if ch == '[' || ch == '{' {
      depth += 1
      if depth > max_depth {
        return true
      }
    } else if ch == ']' || ch == '}' {
      depth -= 1
    }
  }
  false
}
