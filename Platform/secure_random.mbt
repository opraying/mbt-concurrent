/// - **Overlay**: raii-async — live `@Crypto.SecureRandom` (Effect `SecureRandom.layerWebCrypto`): a ChaCha20 DRBG keyed from the operating system's entropy device.

///|
let secure_random_device : String = "/dev/urandom"

///|
/// A live `@Crypto.SecureRandom` (Effect `SecureRandom.layerWebCrypto`). On native it
/// reads a 32-byte seed from `/dev/urandom` once and returns
/// `@Crypto.SecureRandom::from_seed`'s ChaCha20 fast-key-erasure generator, so every
/// later draw is synchronous; `uuid_v7` and `ulid` read `clock` (default
/// `AsyncClock::live()`). wasm and js have no entropy source without FFI, so there it
/// fails with `Unsupported`; so does a native read failure, with the operating-system
/// error in the description. Cancellation yields `Interrupted`.
pub async fn secure_random_live(
  clock? : @Async.AsyncClock,
) -> @Concurrent.Outcome[@Crypto.SecureRandom, @Crypto.CryptoError] noraise {
  let clock = match clock {
    Some(c) => c
    None => @Async.AsyncClock::live()
  }
  pf_run("SecureRandom", "live", Some(secure_random_device), () => {
    Success(secure_random_read_seed(32))
  })
  .map_error(e => {
    @Crypto.CryptoError::make(
      module_name="SecureRandom",
      method_name="live",
      Unsupported(description=e.message()),
    )
  })
  .flat_map(seed => {
    @Crypto.SecureRandom::from_seed(seed, clock=clock.as_clock())
  })
}
