///|
test "default session ids come from the system SecureRandom" {
  // The shared source is the operating system's generator, available on every
  // supported target.
  guard @Crypto.SecureRandom::system() is Success(_) else {
    fail("SecureRandom::system is unavailable")
  }
  let first = random_uuid_v4()
  let source = session_random()
  // Every later id is drawn from the same cached system generator.
  assert_true(session_random_cell.val is Some(_))
  let seen : Map[String, Bool] = Map([])
  seen[first] = true
  for _ in 0..<256 {
    let id = source.uuid_v4()
    assert_eq(id.get_char(14), Some('4'))
    seen[id] = true
    seen[random_uuid_v4()] = true
  }
  assert_eq(seen.length(), 513)
  // Nothing about the ids is reproducible from a fixed seed.
  let fixed = @Crypto.SecureRandom::deterministic(seed=0UL)
  assert_false(seen.contains(fixed.uuid_v4()))
}
