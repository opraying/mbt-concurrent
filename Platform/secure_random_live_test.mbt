///|
async test "secure_random_live seeds a DRBG from /dev/urandom" {
  let a = match @Platform.secure_random_live() {
    Success(r) => r
    Failure(e) => fail("secure_random_live failed: \{e}")
    _ => fail("secure_random_live interrupted")
  }
  let b = match @Platform.secure_random_live() {
    Success(r) => r
    Failure(e) => fail("secure_random_live failed: \{e}")
    _ => fail("secure_random_live interrupted")
  }
  guard a.random_bytes(32) is Success(x) && b.random_bytes(32) is Success(y) else {
    fail("random_bytes failed")
  }
  // Two independent 256-bit seeds never collide in practice.
  assert_true(x != y)
  assert_true(x != Bytes::make(32, b'\x00'))
  // uuid_v7 carries the live Unix time in milliseconds (after 2023-11-14).
  let uuid = a.uuid_v7()
  assert_eq(uuid.get_char(14), Some('7'))
  assert_true(uuid > "018bcfe5-6800")
  // The live generator drives every keyed service.
  let aead = @Crypto.Aead::make(a)
  let key = aead.generate_key(XChaCha20Poly1305)
  guard a.random_bytes(24) is Success(nonce) else { fail("nonce") }
  guard aead.encrypt(key, b"live", nonce~) is Success(boxed) else {
    fail("encrypt")
  }
  assert_eq(aead.decrypt(key, boxed, nonce~), Success(b"live"))
}

///|
async test "secure_random_live uses the supplied clock" {
  let tc = @Concurrent.TestClock::new(start_ms=1_700_000_000_005L)
  let random = match
    @Platform.secure_random_live(clock=@Async.AsyncClock::from_test_clock(tc)) {
    Success(r) => r
    Failure(e) => fail("secure_random_live failed: \{e}")
    _ => fail("secure_random_live interrupted")
  }
  assert_true(random.uuid_v7().has_prefix("018bcfe5-6805-7"))
}
