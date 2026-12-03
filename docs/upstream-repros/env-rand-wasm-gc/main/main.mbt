///|
/// @env.rand returns None on wasm-gc: the target has no entropy source
/// (core/env/env_wasm.mbt: rand_internal always returns false).
fn main {
  let r = @env.rand(16)
  println(
    match r {
      Some(b) => "rand(16) = Some(\{b.length()} bytes)"
      None => "rand(16) = None"
    },
  )
}
