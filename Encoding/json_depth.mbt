///|
/// Whether `text` contains JSON nesting deeper than `max_depth`.
///
/// `@json.parse` no longer accepts a `max_nesting_depth` argument in
/// MoonBit 1.0 RC (passing it is deprecated and omitting it means
/// unbounded), so decoders that promise a nesting bound check the
/// depth themselves before handing text to the core parser. The scan
/// only tracks brackets outside strings (with escape handling); it is
/// not a validator — malformed input still fails in `@json.parse`.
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
