/// - **Overlay**: raii-async — wasm/js stub for `secure_random_live`: no entropy source is reachable without FFI.

///|
fn secure_random_read_seed(_size : Int32) -> Bytes raise PlatformError {
  raise PlatformError::unsupported(
    module_name="SecureRandom",
    method_name="live",
    description="no operating-system entropy source is reachable on this target without FFI",
  )
}
