/// - **Overlay**: raii-async — Effect v4 parity `Sink[Out, In, E]` constructors, effectful transforms, folds, and lifecycle combinators.

///|
/// Create a `Sink` that ignores all input and succeeds with the result of
/// evaluating `effect`.
pub fn[Out, In, E] Sink::from_async(
  effect : async () -> @Concurrent.Outcome[Out, E],
) -> Sink[Out, In, E] {
  Sink::new((_pull, _scope) => run_guarded("Sink::from_async", effect))
}

///|
/// Create a `Sink` that ignores all input and lazily computes `f()` per run.
pub fn[Out, In, E] Sink::sync(f : () -> Out) -> Sink[Out, In, E] {
  Sink::new((_pull, _scope) => @Concurrent.Outcome::Success(f()))
}

///|
/// Lazily build the sink on each run.
pub fn[Out, In, E] Sink::suspend(
  thunk : () -> Sink[Out, In, E],
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, scope) => (thunk().consume_fn)(pull, scope))
}

///|
/// Create a `Sink` that fails lazily with `err()` on each run.
pub fn[Out, In, E] Sink::fail_sync(err : () -> E) -> Sink[Out, In, E] {
  Sink::new((_pull, _scope) => @Concurrent.Outcome::Failure(err()))
}

///|
/// Create a `Sink` that halts lazily with `cause()` on each run.
pub fn[Out, In, E] Sink::fail_cause_sync(
  cause : () -> @Concurrent.Cause[E],
) -> Sink[Out, In, E] {
  Sink::new((_pull, _scope) => @Concurrent.Outcome::from_cause(cause()))
}

///|
/// Create a `Sink` that suspends forever without completing until cancelled.
pub fn[Out, In, E] Sink::never() -> Sink[Out, In, E] {
  Sink::new((_pull, _scope) => {
    let never_q : @aqueue.Queue[Unit] = @aqueue.Queue(kind=Blocking(1))
    let _ = @async.handle_cancellation(() => ignore(never_q.get())) catch {
      _ => None
    }
    @Concurrent.Outcome::Interrupted(UserRequested("Sink::never cancelled"))
  })
}

///|
/// Build a `Sink` by running an effect that produces the inner `Sink`, then
/// consuming the stream with it.
pub fn[Out, In, E] Sink::unwrap(
  effect : async () -> @Concurrent.Outcome[Sink[Out, In, E], E],
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, scope) => {
    match run_guarded("Sink::unwrap", effect) {
      Success(inner) => (inner.consume_fn)(pull, scope)
      other => @Concurrent.Outcome::from_cause(other.to_cause())
    }
  })
}

///|
/// Replace the output of this `Sink` with the constant `value`.
#alias(as_)
pub fn[Out, Out2, In, E] Sink::as_value(
  self : Sink[Out, In, E],
  value : Out2,
) -> Sink[Out2, In, E] {
  self.map(_ => value)
}

///|
/// Transform the output of this `Sink` with an effectful function `f`.
pub fn[Out, Out2, In, E] Sink::map_async(
  self : Sink[Out, In, E],
  f : async (Out) -> @Concurrent.Outcome[Out2, E],
) -> Sink[Out2, In, E] {
  sink_with_leftover((pull, scope) => {
    match (self.consume_fn)(pull, scope) {
      Success((v, leftover)) =>
        run_guarded("Sink::map_async", () => f(v)).map(out2 => (out2, leftover))
      other => @Concurrent.Outcome::from_cause(other.to_cause())
    }
  })
}

///|
/// Transform each incoming element asynchronously before feeding it to `self`.
pub fn[Out, In, In2, E] Sink::map_input_async(
  self : Sink[Out, In, E],
  f : async (In2) -> @Concurrent.Outcome[In, E],
) -> Sink[Out, In2, E] {
  Sink::new((pull, scope) => {
    let mapped : Pull[In, E] = Pull::new(() => {
      match pull.next() {
        Emit(chunk) => {
          let out : Array[In] = Array(capacity=chunk.length())
          for x in chunk {
            match run_guarded("Sink::map_input_async", () => f(x)) {
              Success(v) => out.push(v)
              other => return Halt(other.to_cause())
            }
          }
          Emit(out)
        }
        End => End
        Halt(cause) => Halt(cause)
      }
    })
    self.run_discard_leftover(mapped, scope)
  })
}

///|
/// Transform each incoming chunk asynchronously before feeding it to `self`.
#alias(map_input_array_async)
pub fn[Out, In, In2, E] Sink::map_input_chunks_async(
  self : Sink[Out, In, E],
  f : async (ArrayView[In2]) -> @Concurrent.Outcome[Array[In], E],
) -> Sink[Out, In2, E] {
  Sink::new((pull, scope) => {
    let mapped : Pull[In, E] = Pull::new(() => {
      match pull.next() {
        Emit(chunk) =>
          match run_guarded("Sink::map_input_chunks_async", () => f(chunk[:])) {
            Success(out) => Emit(out)
            other => Halt(other.to_cause())
          }
        End => End
        Halt(cause) => Halt(cause)
      }
    })
    self.run_discard_leftover(mapped, scope)
  })
}

///|
/// Recover from any `@Concurrent.Cause[E]` produced by this `Sink` by running
/// `recover(cause)`.
pub fn[Out, In, E] Sink::catch_cause(
  self : Sink[Out, In, E],
  recover : (@Concurrent.Cause[E]) -> Sink[Out, In, E],
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, scope) => {
    match (self.consume_fn)(pull, scope) {
      Success(v) => @Concurrent.Outcome::Success(v)
      other => {
        let fb = recover(other.to_cause())
        (fb.consume_fn)(pull, scope)
      }
    }
  })
}

///|
/// Register a finalizer on the sink's scope that observes the exit status when
/// the sink finishes.
pub fn[Out, In, E] Sink::on_exit(
  self : Sink[Out, In, E],
  finalizer : async (@Concurrent.ExitStatus) -> Result[Unit, String],
  resource~ : String = "Sink::on_exit",
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, scope) => {
    let child = match scope.fork() {
      Ok(s) => s
      Err(msg) => return @Concurrent.Outcome::Interrupted(UserRequested(msg))
    }
    ignore(child.add_finalizer_or_run(resource, finalizer))
    let out = (self.consume_fn)(pull, child)
    let cleanup = child.close_sequential(out.exit_status(), 5000)
    out.attach_cleanup_failures(cleanup[:], location=resource)
  })
}

///|
/// Ensure `finalizer` runs after this `Sink` finishes regardless of outcome.
pub fn[Out, In, E] Sink::ensuring(
  self : Sink[Out, In, E],
  finalizer : async () -> Unit,
) -> Sink[Out, In, E] {
  self.on_exit(
    _exit => {
      finalizer()
      Ok(())
    },
    resource="Sink::ensuring",
  )
}

///|
/// Sum all incoming elements starting from `Default::default()`.
pub fn[In : Add + Default, E] Sink::sum() -> Sink[In, In, E] {
  sink_fold_all(Default::default(), (acc, x) => acc + x)
}

///|
/// Return the first element satisfying `pred`, stopping early once found, or
/// `None` if the stream ends without a match.
pub fn[In, E] Sink::find(pred : (In) -> Bool) -> Sink[In?, In, E] {
  sink_with_leftover((pull, _scope) => {
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            let x = chunk[i]
            if pred(x) {
              return @Concurrent.Outcome::Success(
                (Some(x), slice_from(chunk, i + 1)),
              )
            }
          }
        End => return @Concurrent.Outcome::Success((None, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Return the first element for which `pred(x)` succeeds with `true`, stopping
/// early once found.
pub fn[In, E] Sink::find_async(
  pred : async (In) -> @Concurrent.Outcome[Bool, E],
) -> Sink[In?, In, E] {
  sink_with_leftover((pull, _scope) => {
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            let x = chunk[i]
            match run_guarded("Sink::find_async", () => pred(x)) {
              Success(true) =>
                return @Concurrent.Outcome::Success(
                  (Some(x), slice_from(chunk, i + 1)),
                )
              Success(false) => ()
              other => return @Concurrent.Outcome::from_cause(other.to_cause())
            }
          }
        End => return @Concurrent.Outcome::Success((None, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Collect elements until `pred(x)` returns `true` (inclusive of the matching
/// element), then stop.
pub fn[In, E] Sink::take_until(pred : (In) -> Bool) -> Sink[Array[In], In, E] {
  sink_with_leftover((pull, _scope) => {
    let out : Array[In] = []
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            let x = chunk[i]
            out.push(x)
            if pred(x) {
              return @Concurrent.Outcome::Success(
                (out, slice_from(chunk, i + 1)),
              )
            }
          }
        End => return @Concurrent.Outcome::Success((out, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Collect elements until `pred(x)` succeeds with `true` (inclusive), then stop.
pub fn[In, E] Sink::take_until_async(
  pred : async (In) -> @Concurrent.Outcome[Bool, E],
) -> Sink[Array[In], In, E] {
  sink_with_leftover((pull, _scope) => {
    let out : Array[In] = []
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            let x = chunk[i]
            out.push(x)
            match run_guarded("Sink::take_until_async", () => pred(x)) {
              Success(true) =>
                return @Concurrent.Outcome::Success(
                  (out, slice_from(chunk, i + 1)),
                )
              Success(false) => ()
              other => return @Concurrent.Outcome::from_cause(other.to_cause())
            }
          }
        End => return @Concurrent.Outcome::Success((out, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Collect elements while `pred(x)` succeeds with `true` (Effect
/// `Sink.takeWhileEffect`). The first element for which it is `false` is consumed
/// and dropped; the rest of its chunk is leftover.
pub fn[In, E] Sink::take_while_async(
  pred : async (In) -> @Concurrent.Outcome[Bool, E],
) -> Sink[Array[In], In, E] {
  sink_with_leftover((pull, _scope) => {
    let out : Array[In] = []
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            let x = chunk[i]
            match run_guarded("Sink::take_while_async", () => pred(x)) {
              Success(true) => out.push(x)
              Success(false) =>
                return @Concurrent.Outcome::Success(
                  (out, slice_from(chunk, i + 1)),
                )
              other => return @Concurrent.Outcome::from_cause(other.to_cause())
            }
          }
        End => return @Concurrent.Outcome::Success((out, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Execute `f` on each incoming chunk while it returns `true`, stopping on the
/// first `false`.
#alias(for_each_while_array)
pub fn[In, E] Sink::for_each_while_chunk(
  f : async (ArrayView[In]) -> @Concurrent.Outcome[Bool, E],
) -> Sink[Unit, In, E] {
  Sink::new((pull, _scope) => {
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          match run_guarded("Sink::for_each_while_chunk", () => f(chunk[:])) {
            Success(true) => ()
            Success(false) => return @Concurrent.Outcome::Success(())
            other => return @Concurrent.Outcome::from_cause(other.to_cause())
          }
        End => return @Concurrent.Outcome::Success(())
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Fold over incoming chunks with initial accumulator `initial`.
#alias(fold_array)
pub fn[Out, In, E] Sink::fold_chunks(
  initial : Out,
  f : (Out, ArrayView[In]) -> Out,
) -> Sink[Out, In, E] {
  Sink::new((pull, _scope) => {
    let mut acc = initial
    for ;; {
      match pull.next() {
        Emit(chunk) => acc = f(acc, chunk[:])
        End => return @Concurrent.Outcome::Success(acc)
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Fold incoming elements starting from a lazily initialized accumulator
/// `initial()` (fresh per run).
pub fn[Out, In, E] Sink::reduce(
  initial : () -> Out,
  f : (Out, In) -> Out,
) -> Sink[Out, In, E] {
  Sink::suspend(() => sink_fold_all(initial(), f))
}

///|
/// Effectfully fold incoming elements starting from a lazily initialized
/// accumulator `initial()`.
pub fn[Out, In, E] Sink::reduce_async(
  initial : () -> Out,
  f : async (Out, In) -> @Concurrent.Outcome[Out, E],
) -> Sink[Out, In, E] {
  Sink::suspend(() => Sink::fold_async(initial(), f))
}

///|
/// Fold incoming elements starting from `initial()` while `cont(acc)` returns
/// `true`, stopping early as soon as `cont(acc)` becomes `false`.
pub fn[Out, In, E] Sink::reduce_while(
  initial : () -> Out,
  cont : (Out) -> Bool,
  f : (Out, In) -> Out,
) -> Sink[Out, In, E] {
  Sink::suspend(() => sink_fold_while(initial(), cont, f))
}

///|
/// Effectfully fold incoming elements starting from `initial()` while
/// `cont(acc)` returns `true`.
pub fn[Out, In, E] Sink::reduce_while_async(
  initial : () -> Out,
  cont : (Out) -> Bool,
  f : async (Out, In) -> @Concurrent.Outcome[Out, E],
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, _scope) => {
    let mut acc = initial()
    if !cont(acc) {
      return @Concurrent.Outcome::Success((acc, []))
    }
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            match
              run_guarded("Sink::reduce_while_async", () => f(acc, chunk[i])) {
              Success(next) => {
                acc = next
                if !cont(acc) {
                  return @Concurrent.Outcome::Success(
                    (acc, slice_from(chunk, i + 1)),
                  )
                }
              }
              other => return @Concurrent.Outcome::from_cause(other.to_cause())
            }
          }
        End => return @Concurrent.Outcome::Success((acc, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Run `summary` before and after `self` executes and return `(result, f(before, after))`.
pub fn[Out, In, E, S, B] Sink::summarized(
  self : Sink[Out, In, E],
  summary : async () -> @Concurrent.Outcome[S, E],
  f : (S, S) -> B,
) -> Sink[(Out, B), In, E] {
  sink_with_leftover((pull, scope) => {
    let start = match run_guarded("Sink::summarized", summary) {
      Success(v) => v
      other => return @Concurrent.Outcome::from_cause(other.to_cause())
    }
    let (out, leftover) = match (self.consume_fn)(pull, scope) {
      Success(pair) => pair
      other => return @Concurrent.Outcome::from_cause(other.to_cause())
    }
    let end = match run_guarded("Sink::summarized", summary) {
      Success(v) => v
      other => return @Concurrent.Outcome::from_cause(other.to_cause())
    }
    @Concurrent.Outcome::Success(((out, f(start, end)), leftover))
  })
}

///|
/// Run this `Sink` and return its output paired with the elapsed
/// `@Concurrent.Duration` measured on `clock`.
pub fn[Out, In, E] Sink::with_duration(
  self : Sink[Out, In, E],
  clock? : @Async.AsyncClock,
) -> Sink[(Out, @Concurrent.Duration), In, E] {
  let clk = clock.unwrap_or(@Async.AsyncClock::live())
  self.summarized(() => @Concurrent.Outcome::Success(clk.now_ms()), (start, end) => {
    let delta = if end >= start { end - start } else { 0L }
    @Concurrent.Duration::millis(delta)
  })
}

///|
/// Provide a `@Layer.Context` to this `Sink`, merging its services into the
/// active context for the duration of consumption.
pub fn[Out, In, E] Sink::provide_context(
  self : Sink[Out, In, E],
  context : @Layer.Context,
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, scope) => {
    let merged = active_context().merge(context)
    with_context(merged, () => (self.consume_fn)(pull, scope))
  })
}

///|
/// Provide a single typed service for `tag` to this `Sink` for the duration of
/// consumption.
pub fn[S, Out, In, E] Sink::provide_service(
  self : Sink[Out, In, E],
  tag : @Layer.ServiceTag[S],
  service : S,
) -> Sink[Out, In, E] {
  self.provide_context(@Layer.Context::make(tag, service))
}
