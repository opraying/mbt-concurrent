///|
test "add small numbers" {
  assert_eq(@lib.add(1, 2), 3)
}

///|
test "add negative numbers" {
  assert_eq(@lib.add(-1, -2), -3)
}
