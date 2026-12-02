/// - **Overlay**: stdlib-traits — `Redacted[T]` secret wrapper that masks values in `Show` and `@debug.Debug` output.

///|
/// Wrapper for sensitive values that always renders as `"<redacted>"` (or
/// `"<redacted:LABEL>"` when labeled) in `Show`, `@debug.Debug`, and `@json.ToJson` output.
pub struct Redacted[T] {
  priv mut val : T?
  priv label_ : String?
}

///|
/// Wrap a sensitive `value` inside `Redacted[T]`, optionally attaching a diagnostic `label`.
#alias(new)
pub fn[T] Redacted::make(value : T, label? : String) -> Redacted[T] {
  let label_ = match label {
    Some(s) if !s.is_empty() => Some(s)
    _ => None
  }
  { val: Some(value), label_, }
}

///|
/// Return the optional diagnostic label attached to this `Redacted[T]`.
pub fn[T] Redacted::label(self : Redacted[T]) -> String? {
  self.label_
}

///|
/// Explicitly unwrap the underlying sensitive value. Aborts if the value has been
/// cleared by `Redacted::wipe_unsafe`.
pub fn[T] Redacted::value(self : Redacted[T]) -> T {
  match self.val {
    Some(v) => v
    None =>
      match self.label_ {
        Some(lbl) =>
          abort("Unable to get redacted value with label: \"\{lbl}\"")
        None => abort("Unable to get redacted value")
      }
  }
}

///|
/// Clear the stored secret reference in place so subsequent `Redacted::value` calls
/// abort and the underlying object can be reclaimed by GC. Returns `true` on the
/// first wipe and `false` if already wiped.
pub fn[T] Redacted::wipe_unsafe(self : Redacted[T]) -> Bool {
  match self.val {
    Some(_) => {
      self.val = None
      true
    }
    None => false
  }
}

///|
/// Build an `@Data.Equivalence[Redacted[T]]` comparing wrapped secrets through `elem_eq`
/// without exposing their values at call sites. Safe after `wipe_unsafe`.
pub fn[T] Redacted::make_equivalence(
  elem_eq : @Data.Equivalence[T],
) -> @Data.Equivalence[Redacted[T]] {
  @Data.Equivalence::make((x, y) => {
    match (x.val, y.val) {
      (Some(a), Some(b)) => elem_eq.equals(a, b)
      (None, None) => true
      _ => false
    }
  })
}

///|
/// Transform the wrapped value while preserving redaction semantics and label.
pub fn[T, U] Redacted::map(self : Redacted[T], f : (T) -> U) -> Redacted[U] {
  { val: Some(f(self.value())), label_: self.label_, }
}

///|
/// Compare two redacted values by their underlying contents without panicking after `wipe_unsafe`.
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
pub impl[T : Hash] Hash for Redacted[T] with fn hash_combine(self, hasher) {
  Hash::hash_combine(self.val, hasher)
}

///|
fn[T] redacted_placeholder(r : Redacted[T]) -> String {
  match r.label_ {
    Some(lbl) => "<redacted:\{lbl}>"
    None => "<redacted>"
  }
}

///|
pub impl[T] Show for Redacted[T] with fn output(self, logger) {
  logger.write_string(redacted_placeholder(self))
}

///|
pub extend Redacted with Show::{output, to_string}

///|
pub impl[T] @debug.Debug for Redacted[T] with fn to_repr(self) {
  @debug.Repr::string(redacted_placeholder(self))
}

///|
pub impl[T] @json.ToJson for Redacted[T] with fn to_json(self) {
  @json.Json::string(redacted_placeholder(self))
}

///|
pub extend Redacted with @json.ToJson::{to_json}
