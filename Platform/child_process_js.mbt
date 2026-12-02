/// - **Overlay**: raii-async — JS target stub for `ChildProcessSpawner::live()` reporting `PlatformError` `Unsupported`.

///|
/// Live `ChildProcessSpawner` backed by `moonbitlang/core/async/process` on `native` and
/// `wasm` (on `js`, spawning fails with `PlatformError` `Unsupported`).
pub fn ChildProcessSpawner::live() -> ChildProcessSpawner {
  ChildProcessSpawner::make((_cmd, _scope) => {
    Failure(
      PlatformError::unsupported(
        module_name="ChildProcessSpawner",
        method_name="spawn",
        description="live child process spawning is not supported on the js target",
      ),
    )
  })
}

///|
/// A layer providing `ChildProcessSpawner::live()` under `ChildProcessSpawner::tag()`.
pub fn[E] ChildProcessSpawner::layer_live() -> @Layer.Layer[E] {
  ChildProcessSpawner::live().layer()
}
