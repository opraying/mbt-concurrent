/// - **Overlay**: stdlib-traits — `PrimaryKey` trait: a stable string identity for values (cache keys, deduplication, persistence).

///|
/// A value that exposes a stable string identifier.
///
/// The key is application-defined: two values with the same key are treated as
/// the same entity by key-based caches, request deduplication and persistence.
/// It is independent of `Eq` / `Hash`.
///
/// Read it with `@Data.PrimaryKey::primary_key(value)` (Effect's
/// `PrimaryKey.value(value)`), or `value.primary_key()` on a type parameter
/// bounded by `PrimaryKey`.
pub(open) trait PrimaryKey {
  fn primary_key(Self) -> String
}

///|
/// Extract the stable string primary key from any value implementing `PrimaryKey`
/// (Effect `PrimaryKey.value` parity).
pub fn[A : PrimaryKey] primary_key_value(value : A) -> String {
  value.primary_key()
}
