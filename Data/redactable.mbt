/// - **Overlay**: stdlib-traits — `Redactable` trait: a value that supplies its own log-safe replacement text.

///|
/// A value that knows how to present itself without leaking sensitive data.
///
/// `redact` returns the text that loggers, formatters and tracers should emit
/// instead of the value's ordinary `Show` output (for example a masked API key).
/// Unlike Effect's `symbolRedactable` method it takes no fiber context: `Data`
/// is pure and synchronous. For wrapping a secret so it cannot be printed at all,
/// see `@Config.Redacted`.
pub(open) trait Redactable {
  fn redact(Self) -> String
}

///|
/// Return the redacted log-safe representation of any value implementing `Redactable`
/// (Effect `Redactable.redact` parity).
pub fn[A : Redactable] redact_value(value : A) -> String {
  value.redact()
}

///|
/// Return the redacted representation from a value implementing `Redactable`
/// (Effect `Redactable.getRedacted` parity).
pub fn[A : Redactable] get_redacted(value : A) -> String {
  value.redact()
}
