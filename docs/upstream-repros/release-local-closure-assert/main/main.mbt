///|
/// moonc v0.10.22 asserts (moonc.ml line 422923) in release mode, on every
/// backend, when a local non-async closure that contains an early `return`
/// is called from a lambda that is used as an `async` function value.
/// The debug build is fine. Passing `f` directly (`f` instead of
/// `x => f(x)`), or removing the early `return`, avoids the crash.
fn make() -> async (Int32) -> Int32 {
  let f = fn(x : Int32) -> Int32 {
    if x > 0 {
      return 403
    }
    204
  }
  x => f(x)
}

///|
fn main {
  ignore(make())
  println("built and ran")
}
