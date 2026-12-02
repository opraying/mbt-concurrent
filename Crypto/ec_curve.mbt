/// - **Overlay**: builder-values — Effect-v4 `Curve` (P-256 / P-384 / P-521) shared by `Signature` (ECDSA) and `KeyAgreement` (ECDH).

///|
/// A NIST prime curve (Effect `Signature.Curve` / `KeyAgreement.Curve`).
#derive(Eq, Hash, @debug.Debug)
pub(all) enum EcCurve {
  P256
  P384
  P521
}

///|
/// The Web Crypto / JWK name: `"P-256"`, `"P-384"` or `"P-521"`.
pub fn EcCurve::name(self : EcCurve) -> String {
  match self {
    P256 => "P-256"
    P384 => "P-384"
    P521 => "P-521"
  }
}

///|
/// Coordinate and private-scalar size in bytes (32, 48 or 66).
pub fn EcCurve::coordinate_size(self : EcCurve) -> Int32 {
  match self {
    P256 => 32
    P384 => 48
    P521 => 66
  }
}

///|
pub impl Show for EcCurve with fn output(self, logger) {
  logger.write_string(self.name())
}

///|
pub extend EcCurve with Show::{output, to_string}
