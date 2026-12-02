/// - **Overlay**: raii-async — JS target no-op for `Runtime` OS signal-cancellation registration.

///|
fn runtime_install_signals(_signals : ArrayView[ProcessSignal]) -> Unit {
  ()
}

///|
fn host_platform_current() -> HostPlatform {
  Linux
}
