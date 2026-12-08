/// - **Overlay**: builder-values — Version metadata for pure-MoonBit `opraying/concurrent`.

///|
let current_version : Ref[String] = { val: version(), }

///|
/// Return the current `opraying/concurrent` SDK version string.
pub fn version() -> String {
  "0.7.0"
}

///|
/// Return the current runtime version string, defaulting to `version()` unless
/// overridden via `set_current_version` (Effect `Version.getCurrentVersion` parity).
pub fn get_current_version() -> String {
  current_version.val
}

///|
/// Override the runtime version string returned by `get_current_version`
/// (Effect `Version.setCurrentVersion` parity).
pub fn set_current_version(ver : String) -> Unit {
  current_version.val = ver
}
