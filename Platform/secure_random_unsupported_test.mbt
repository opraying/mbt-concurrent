///|
async test "secure_random_live is Unsupported without an entropy source" {
  match @Platform.secure_random_live() {
    Failure(e) => {
      assert_eq(e.module_name(), "SecureRandom")
      assert_eq(e.method_name(), "live")
      assert_true(e.reason() is Unsupported(..))
    }
    _ => fail("expected Unsupported")
  }
}
