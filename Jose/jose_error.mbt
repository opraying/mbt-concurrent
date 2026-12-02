/// - **Overlay**: sum-view — Effect-v4 `JoseError` and its reasons, plus the `JwtError` union of JOSE and schema failures.

///|
/// A registered JWT claim, or the `typ` header, named by a
/// `ClaimValidationFailed` reason (Effect `ClaimValidationFailed.claim`).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum JwtClaim {
  Iss
  Sub
  Aud
  Exp
  Nbf
  Iat
  Jti
  Typ
}

///|
/// The claim or header name: `"iss"`, `"sub"`, `"aud"`, `"exp"`, `"nbf"`, `"iat"`,
/// `"jti"` or `"typ"`.
pub fn JwtClaim::name(self : JwtClaim) -> String {
  match self {
    Iss => "iss"
    Sub => "sub"
    Aud => "aud"
    Exp => "exp"
    Nbf => "nbf"
    Iat => "iat"
    Jti => "jti"
    Typ => "typ"
  }
}

///|
pub impl Show for JwtClaim with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend JwtClaim with Show::{output, to_string}

///|
/// Why a claim failed validation (Effect `ClaimValidationFailed.reason`).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum ClaimFailure {
  Invalid
  Missing
  Mismatch
  Expired
  NotYetValid
  TooOld
  Future
}

///|
/// Effect's name of the failure: `"invalid"`, `"missing"`, `"mismatch"`, `"expired"`,
/// `"notYetValid"`, `"tooOld"` or `"future"`.
pub fn ClaimFailure::name(self : ClaimFailure) -> String {
  match self {
    Invalid => "invalid"
    Missing => "missing"
    Mismatch => "mismatch"
    Expired => "expired"
    NotYetValid => "notYetValid"
    TooOld => "tooOld"
    Future => "future"
  }
}

///|
pub impl Show for ClaimFailure with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend ClaimFailure with Show::{output, to_string}

///|
/// Why a JOSE operation failed (Effect `JoseErrorReason`).
///
/// Reasons for configuration, transport and key-import problems carry a
/// `description`. Reasons for failed authentication carry nothing: they never
/// describe tokens, claims, plaintext or key material. Map them before they reach a
/// client (for example `SignatureVerificationFailed` to a 401); verification detail
/// sent to clients is how oracles leak.
#derive(Eq, @debug.Debug)
pub(all) enum JoseErrorReason {
  /// A malformed serialization, header or payload, or an unsupported header
  /// parameter such as an unrecognized `crit` extension.
  InvalidToken(description~ : String)
  /// Key material that cannot be imported, or that does not fit the algorithm.
  InvalidKey(description~ : String)
  /// A crypto backend failure other than a rejected key. The backend's own
  /// description is omitted because it may describe secret material.
  CryptoFailed(
    description~ : String,
    module_name~ : String,
    method_name~ : String,
    reason~ : String,
  )
  /// An option rejected before any work, such as a non-HTTPS key-set URL.
  InvalidArgument(description~ : String)
  /// The token's `alg` is not the key's algorithm or is outside the allowlist.
  AlgorithmNotAllowed
  /// The signature does not authenticate the token.
  SignatureVerificationFailed
  /// The ciphertext fails authenticated decryption.
  DecryptionFailed
  /// No key in the set matches the algorithm and key id.
  KeyNotFound
  /// More than one key in the set matches the algorithm and key id.
  AmbiguousKey
  /// A remote key set cannot be fetched or read, is cooling down after a failed
  /// fetch, or is closed.
  KeySetUnavailable(description~ : String)
  /// A registered claim or the `typ` header is missing, malformed, different from
  /// the expected value, or outside its validity window.
  ClaimValidationFailed(claim~ : JwtClaim, reason~ : ClaimFailure)
}

///|
/// The Effect tag of this reason (`"InvalidToken"`, `"AlgorithmNotAllowed"`, ...).
pub fn JoseErrorReason::tag(self : JoseErrorReason) -> String {
  match self {
    InvalidToken(..) => "InvalidToken"
    InvalidKey(..) => "InvalidKey"
    CryptoFailed(..) => "CryptoFailed"
    InvalidArgument(..) => "InvalidArgument"
    AlgorithmNotAllowed => "AlgorithmNotAllowed"
    SignatureVerificationFailed => "SignatureVerificationFailed"
    DecryptionFailed => "DecryptionFailed"
    KeyNotFound => "KeyNotFound"
    AmbiguousKey => "AmbiguousKey"
    KeySetUnavailable(..) => "KeySetUnavailable"
    ClaimValidationFailed(..) => "ClaimValidationFailed"
  }
}

///|
/// Human-readable message of this reason, in Effect's wording.
pub fn JoseErrorReason::message(self : JoseErrorReason) -> String {
  match self {
    InvalidToken(description~)
    | InvalidKey(description~)
    | InvalidArgument(description~)
    | KeySetUnavailable(description~) => description
    CryptoFailed(description~, module_name~, method_name~, reason~) =>
      "\{description} (\{module_name}.\{method_name}: \{reason})"
    AlgorithmNotAllowed => "The token algorithm is not allowed"
    SignatureVerificationFailed => "Could not verify the signature"
    DecryptionFailed => "Could not decrypt the token"
    KeyNotFound => "No key matches the algorithm and key id"
    AmbiguousKey => "More than one key matches the algorithm and key id"
    ClaimValidationFailed(claim~, reason~) =>
      "The \{claim.name()} claim failed validation: \{reason.name()}"
  }
}

///|
pub impl Show for JoseErrorReason with fn output(self, logger) {
  logger.write_string(self.tag())
  logger.write_string(": ")
  logger.write_string(self.message())
}

///|
pub extend JoseErrorReason with Show::{output, to_string}

///|
/// Error returned by every fallible JOSE operation (Effect `JoseError`). Every
/// failure is one `JoseError` whose `reason` says what went wrong.
#derive(Eq, @debug.Debug)
pub(all) suberror JoseError {
  JoseError(reason~ : JoseErrorReason)
}

///|
/// Construct a `JoseError` carrying `reason`.
pub fn JoseError::make(reason : JoseErrorReason) -> JoseError {
  JoseError(reason~)
}

///|
/// Why the operation failed.
pub fn JoseError::reason(self : JoseError) -> JoseErrorReason {
  let JoseError(reason~) = self
  reason
}

///|
/// The reason's message (Effect `JoseError.message`).
pub fn JoseError::message(self : JoseError) -> String {
  self.reason().message()
}

///|
pub impl Show for JoseError with fn output(self, logger) {
  logger.write_string("JoseError(")
  logger.write_string(self.reason().tag())
  logger.write_string("): ")
  logger.write_string(self.message())
}

///|
pub extend JoseError with Show::{output, to_string}

///|
/// Failures of JWT operations (Effect `Jwt.JwtError`): a JOSE failure, or a
/// schema failure while encoding or decoding the application claims.
pub(all) suberror JwtError {
  Jose(JoseError)
  Schema(@Schema.SchemaError)
}

///|
/// The JOSE reason, when this is a JOSE failure.
pub fn JwtError::jose_reason(self : JwtError) -> JoseErrorReason? {
  match self {
    Jose(e) => Some(e.reason())
    Schema(_) => None
  }
}

///|
/// Human-readable message of this failure.
pub fn JwtError::message(self : JwtError) -> String {
  match self {
    Jose(e) => e.message()
    Schema(e) => Show::to_string(e)
  }
}

///|
pub impl Show for JwtError with fn output(self, logger) {
  match self {
    Jose(e) => Show::output(e, logger)
    Schema(e) => {
      logger.write_string("SchemaError: ")
      Show::output(e, logger)
    }
  }
}

///|
pub extend JwtError with Show::{output, to_string}
