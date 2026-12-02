/// - **Overlay**: algebraic-data — Effect-v4-style `Take[A, E]` single-step stream signal distinguishing emitted chunks, clean end-of-stream, and lossless `Cause[E]` halts.

///|
/// Reified single-step stream signal separating a chunk of emitted elements (`Chunk`),
/// clean end-of-stream (`End`), and lossless error/defect/interruption (`Halt`).
#derive(Eq, @debug.Debug)
pub(all) enum Take[A, E] {
  Chunk(Array[A])
  End
  Halt(@Concurrent.Cause[E])
}

///|
pub impl[A : @debug.Debug, E : @debug.Debug] Show for Take[A, E] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend Take with Show::{output}

///|
/// Construct a `Take[A, E]` containing a snapshot of `items`.
pub fn[A, E] Take::chunk(items : ArrayView[A]) -> Take[A, E] {
  Chunk(items.to_owned())
}

///|
/// Construct a single-element `Take[A, E]` chunk.
pub fn[A, E] Take::single(value : A) -> Take[A, E] {
  Chunk([value])
}

///|
/// Construct a clean end-of-stream `Take[A, E]`.
pub fn[A, E] Take::end() -> Take[A, E] {
  End
}

///|
/// Construct a halting `Take[A, E]` carrying typed domain failure `err`.
pub fn[A, E] Take::fail(err : E) -> Take[A, E] {
  Halt(@Concurrent.Cause::fail(err))
}

///|
/// Construct a halting `Take[A, E]` carrying lossless `@Concurrent.Cause[E]`.
pub fn[A, E] Take::fail_cause(cause : @Concurrent.Cause[E]) -> Take[A, E] {
  Halt(cause)
}

///|
/// Construct a halting `Take[A, E]` carrying unexpected `@Concurrent.Defect`.
pub fn[A, E] Take::die(defect : @Concurrent.Defect) -> Take[A, E] {
  Halt(@Concurrent.Cause::die(defect))
}

///|
/// Convert a `PullStep[A, E]` into its equivalent `Take[A, E]`.
pub fn[A, E] Take::from_pull_step(step : PullStep[A, E]) -> Take[A, E] {
  match step {
    Emit(chunk) => Chunk(chunk)
    End => End
    Halt(cause) => Halt(cause)
  }
}

///|
/// Convert this `Take[A, E]` into its equivalent `PullStep[A, E]`.
pub fn[A, E] Take::to_pull_step(self : Take[A, E]) -> PullStep[A, E] {
  match self {
    Chunk(chunk) => Emit(chunk)
    End => End
    Halt(cause) => Halt(cause)
  }
}

///|
/// Transform all elements inside a `Chunk` with pure function `f`, leaving `End` and `Halt` unchanged.
pub fn[A, B, E] Take::map(self : Take[A, E], f : (A) -> B) -> Take[B, E] {
  match self {
    Chunk(chunk) => {
      let out : Array[B] = Array(capacity=chunk.length())
      for x in chunk {
        out.push(f(x))
      }
      Chunk(out)
    }
    End => End
    Halt(cause) => Halt(cause)
  }
}

///|
/// Return `true` if this `Take` is a `Chunk`.
pub fn[A, E] Take::is_chunk(self : Take[A, E]) -> Bool {
  match self {
    Chunk(_) => true
    _ => false
  }
}

///|
/// Return `true` if this `Take` signals clean end-of-stream (`End`).
pub fn[A, E] Take::is_end(self : Take[A, E]) -> Bool {
  match self {
    End => true
    _ => false
  }
}

///|
/// Return `true` if this `Take` halted with any `@Concurrent.Cause[E]` (failure, defect, or interruption).
pub fn[A, E] Take::is_halt(self : Take[A, E]) -> Bool {
  match self {
    Halt(_) => true
    _ => false
  }
}

///|
/// Return `true` if this `Take` halted with at least one typed domain failure `E`.
pub fn[A, E] Take::is_failure(self : Take[A, E]) -> Bool {
  match self {
    Halt(cause) => cause.first_failure() is Some(_)
    _ => false
  }
}

///|
/// Convert this `Take[A, E]` into a single-step `Pull[A, E]` that yields the
/// take's chunk/halt once and `End` thereafter.
pub fn[A, E] Take::to_pull(self : Take[A, E]) -> Pull[A, E] {
  let emitted : Ref[Bool] = { val: false, }
  Pull::new(() => {
    if emitted.val {
      return End
    }
    emitted.val = true
    self.to_pull_step()
  })
}
