///|
test "Filter::map transforms passes and keeps failures" {
  let even = @Data.Filter::make((n : Int32) => {
    if n % 2 == 0 {
      Ok(n)
    } else {
      Err("odd \{n}")
    }
  })
  let doubled = even.map(n => n * 2)
  assert_eq(doubled.to_result(4), Ok(8))
  assert_eq(doubled.to_result(3), Err("odd 3"))
  assert_eq(doubled.filter_map([1, 2, 3, 4][:]), [4, 8])
}
