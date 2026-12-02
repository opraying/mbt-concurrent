/// - **Overlay**: sum-view — Effect-v4 `CryptoError` with its `InvalidArgument` / `InvalidKey` / `DecryptionFailed` / `Unsupported` / `NotExtractable` reasons.

///|
/// Why a crypto operation failed (Effect `CryptoErrorReason`).
///
/// `DecryptionFailed` deliberately carries no detail: a wrong key, a tampered
/// ciphertext, a wrong nonce or associated data, and bad padding all look the same.
#derive(Eq, @debug.Debug)
pub(all) enum CryptoErrorReason {
  InvalidArgument(description~ : String)
  InvalidKey(description~ : String)
  DecryptionFailed
  Unsupported(description~ : String)
  NotExtractable(description~ : String)
}

///|
/// The Effect tag of this reason (`"InvalidArgument"`, `"DecryptionFailed"`, ...).
pub fn CryptoErrorReason::tag(self : CryptoErrorReason) -> String {
  match self {
    InvalidArgument(..) => "InvalidArgument"
    InvalidKey(..) => "InvalidKey"
    DecryptionFailed => "DecryptionFailed"
    Unsupported(..) => "Unsupported"
    NotExtractable(..) => "NotExtractable"
  }
}

///|
/// Human-readable message of this reason (Effect `reason.message`).
pub fn CryptoErrorReason::message(self : CryptoErrorReason) -> String {
  match self {
    InvalidArgument(description~)
    | InvalidKey(description~)
    | Unsupported(description~)
    | NotExtractable(description~) => description
    DecryptionFailed => "Could not decrypt the data"
  }
}

///|
pub impl Show for CryptoErrorReason with fn output(self, logger) {
  logger.write_string(self.tag())
  logger.write_string(": ")
  logger.write_string(self.message())
}

///|
pub extend CryptoErrorReason with Show::{output, to_string}

///|
/// Error returned by every fallible crypto operation (Effect `CryptoError`):
/// the service (`module_name`, e.g. `"Aead"`), the operation (`method_name`,
/// e.g. `"decrypt"`) and the `reason`.
#derive(Eq, @debug.Debug)
pub(all) suberror CryptoError {
  CryptoError(
    module_name~ : String,
    method_name~ : String,
    reason~ : CryptoErrorReason,
  )
}

///|
/// Construct a `CryptoError` for `module_name.method_name` failing with `reason`.
pub fn CryptoError::make(
  module_name~ : String,
  method_name~ : String,
  reason : CryptoErrorReason,
) -> CryptoError {
  CryptoError(module_name~, method_name~, reason~)
}

///|
/// The service that failed (`"Aead"`, `"Kdf"`, ...).
pub fn CryptoError::module_name(self : CryptoError) -> String {
  let CryptoError(module_name~, ..) = self
  module_name
}

///|
/// The operation that failed (`"encrypt"`, `"derive"`, ...).
pub fn CryptoError::method_name(self : CryptoError) -> String {
  let CryptoError(method_name~, ..) = self
  method_name
}

///|
/// Why the operation failed.
pub fn CryptoError::reason(self : CryptoError) -> CryptoErrorReason {
  let CryptoError(reason~, ..) = self
  reason
}

///|
/// Message in Effect's format: `Module.method: reason message`.
pub fn CryptoError::message(self : CryptoError) -> String {
  let CryptoError(module_name~, method_name~, reason~) = self
  "\{module_name}.\{method_name}: \{reason.message()}"
}

///|
pub impl Show for CryptoError with fn output(self, logger) {
  logger.write_string(self.message())
}

///|
pub extend CryptoError with Show::{output, to_string}

///|
fn[A] crypto_fail(
  module_name : String,
  method_name : String,
  reason : CryptoErrorReason,
) -> @Concurrent.Outcome[A, CryptoError] {
  @Concurrent.Outcome::Failure(CryptoError(module_name~, method_name~, reason~))
}

///|
fn[A] invalid_argument(
  module_name : String,
  method_name : String,
  description : String,
) -> @Concurrent.Outcome[A, CryptoError] {
  crypto_fail(module_name, method_name, InvalidArgument(description~))
}

///|
fn[A] invalid_key(
  module_name : String,
  method_name : String,
  description : String,
) -> @Concurrent.Outcome[A, CryptoError] {
  crypto_fail(module_name, method_name, InvalidKey(description~))
}

///|
fn[A] decryption_failed(
  module_name : String,
  method_name : String,
) -> @Concurrent.Outcome[A, CryptoError] {
  crypto_fail(module_name, method_name, DecryptionFailed)
}
