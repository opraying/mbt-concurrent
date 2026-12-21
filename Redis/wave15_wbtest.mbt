///|
test "json_escape escapes control characters U+0000..U+001F" {
  assert_eq(
    json_escape("a\u{00}b\u{07}c\u{1f}d"),
    "\"a\\u0000b\\u0007c\\u001fd\"",
  )
  assert_eq(json_escape("\"\\\n\r\t"), "\"\\\"\\\\\\n\\r\\t\"")
}
