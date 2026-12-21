///|
test "LineSplitter: Effect NDJSON line endings across chunks" {
  let s = LineSplitter::new(16)
  assert_eq(s.feed("a\nb"), Some(["a"]))
  assert_eq(s.feed("c\r"), Some(["bc"]))
  // the \n of a split \r\n is not an empty line
  assert_eq(s.feed("\nd\r\re\r\n"), Some(["d", "", "e"]))
  assert_eq(s.feed(""), Some([]))
  assert_eq(s.feed("\n"), Some([""]))
  assert_eq(ndjson_chunk(["x", "y"]), "x\ny\n")
  assert_true(is_blank_line(" \t"))
  assert_false(is_blank_line(" x"))
}

///|
test "LineSplitter: an over-long pending line is rejected" {
  let s = LineSplitter::new(4)
  assert_eq(s.feed("abcd\n"), Some(["abcd"]))
  assert_eq(s.feed("abc"), Some([]))
  assert_eq(s.feed("de"), None)
  let t = LineSplitter::new(4)
  assert_eq(t.feed("abcde\n"), None)
}

///|
test "LineSplitter: rejects oversized chunk before writing to pending buffer" {
  let s = LineSplitter::new(4)
  assert_eq(s.feed("ab"), Some([]))
  assert_eq(s.pending_len, 2)
  // Chunk of 3 bytes would exceed limit 4; must fail without mutating pending_len
  assert_eq(s.feed("cde"), None)
  assert_eq(s.pending_len, 2)
  let t = LineSplitter::new(4)
  assert_eq(t.feed("abcdef\n"), None)
  assert_eq(t.pending_len, 0)
}
