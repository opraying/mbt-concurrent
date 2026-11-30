/// - **Overlay**: stdlib-traits — `Redacted[T]` secret wrapper that masks values in `Show` and `@debug.Debug` output.

///|
/// Wrapper for sensitive values that always renders as `"<redacted>"` in `Show` and `@debug.Debug`.
pub struct Redacted[T] {
  priv val : T
}

///|
/// Wrap a sensitive `value` inside `Redacted[T]`.
#alias(new)
pub fn[T] Redacted::make(value : T) -> Redacted[T] {
  { val: value, }
}

///|
/// Explicitly unwrap the underlying sensitive value.
pub fn[T] Redacted::value(self : Redacted[T]) -> T {
  self.val
}

///|
/// Transform the wrapped value while preserving redaction semantics.
pub fn[T, U] Redacted::map(self : Redacted[T], f : (T) -> U) -> Redacted[U] {
  { val: f(self.val), }
}

///|
/// Compare two redacted values by their underlying contents.
pub fn[T : Eq] Redacted::equals(
  self : Redacted[T],
  other : Redacted[T],
) -> Bool {
  self.val == other.val
}

///|
pub impl[T : Eq] Eq for Redacted[T] with fn equal(self, other) {
  self.val == other.val
}

///|
pub impl[T] Show for Redacted[T] with fn output(_self, logger) {
  logger.write_string("<redacted>")
}

///|
pub extend Redacted with Show::{output, to_string}

///|
pub impl[T] @debug.Debug for Redacted[T] with fn to_repr(_self) {
  @debug.Repr::string("<redacted>")
}
