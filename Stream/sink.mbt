/// - **Overlay**: raii-async — Composable `Sink[Out, In, E]` consumers and scoped `Stream::run*` executors.

///|
/// Composable asynchronous stream consumer reducing elements of type `In` into a
/// final `@Concurrent.Outcome[Out, E]` inside the stream's `@Async.AsyncScope`.
pub struct Sink[Out, In, E] {
  priv consume_fn : async (Pull[In, E], @Async.AsyncScope) -> @Concurrent.Outcome[
    (Out, Array[In]),
    E,
  ]
}

///|
fn[Out, In, E] sink_with_leftover(
  consume_fn : async (Pull[In, E], @Async.AsyncScope) -> @Concurrent.Outcome[
    (Out, Array[In]),
    E,
  ],
) -> Sink[Out, In, E] {
  { consume_fn, }
}

///|
async fn[Out, In, E] Sink::run_discard_leftover(
  self : Sink[Out, In, E],
  pull : Pull[In, E],
  scope : @Async.AsyncScope,
) -> @Concurrent.Outcome[Out, E] {
  (self.consume_fn)(pull, scope).map(pair => pair.0)
}

///|
/// Construct a `Sink[Out, In, E]` from a pull-consuming async closure.
pub fn[Out, In, E] Sink::new(
  consume_fn : async (Pull[In, E], @Async.AsyncScope) -> @Concurrent.Outcome[
    Out,
    E,
  ],
) -> Sink[Out, In, E] {
  { consume_fn: (pull, scope) => consume_fn(pull, scope).map(v => (v, [])), }
}

///|
/// Collect all stream elements into an `Array[In]`.
#alias(collect)
pub fn[In, E] Sink::collect_all() -> Sink[Array[In], In, E] {
  Sink::new((pull, _scope) => {
    let out : Array[In] = []
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for x in chunk {
            out.push(x)
          }
        End => return @Concurrent.Outcome::Success(out)
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Consume and discard all stream elements until `End`.
pub fn[In, E] Sink::drain() -> Sink[Unit, In, E] {
  Sink::new((pull, _scope) => {
    for ;; {
      match pull.next() {
        Emit(_) => ()
        End => return @Concurrent.Outcome::Success(())
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Count the total number of elements emitted by the stream.
pub fn[In, E] Sink::count() -> Sink[Int32, In, E] {
  Sink::new((pull, _scope) => {
    let mut n : Int32 = 0
    for ;; {
      match pull.next() {
        Emit(chunk) => n = n + chunk.length()
        End => return @Concurrent.Outcome::Success(n)
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Consume at most the first element of the stream and return `Some(first)`,
/// or `None` if the stream is empty. Stops immediately without pulling further chunks.
pub fn[In, E] Sink::head() -> Sink[In?, In, E] {
  sink_with_leftover((pull, _scope) => {
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          if !chunk.is_empty() {
            return @Concurrent.Outcome::Success(
              (Some(chunk[0]), slice_from(chunk, 1)),
            )
          }
        End => return @Concurrent.Outcome::Success((None, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Consume the entire stream and return `Some(last)`, or `None` if empty.
pub fn[In, E] Sink::last() -> Sink[In?, In, E] {
  Sink::new((pull, _scope) => {
    let mut last_opt : In? = None
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          if !chunk.is_empty() {
            last_opt = Some(chunk[chunk.length() - 1])
          }
        End => return @Concurrent.Outcome::Success(last_opt)
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Fold every element left-to-right starting from `initial` (the body of
/// `Sink::reduce` and the `sum` sinks).
fn[Out, In, E] sink_fold_all(
  initial : Out,
  f : (Out, In) -> Out,
) -> Sink[Out, In, E] {
  Sink::new((pull, _scope) => {
    let mut acc = initial
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for x in chunk {
            acc = f(acc, x)
          }
        End => return @Concurrent.Outcome::Success(acc)
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Fold elements while `cont(acc)` holds, checking it on `initial` first
/// (the body of `Sink::reduce_while`); the rest of the chunk is leftover.
fn[Out, In, E] sink_fold_while(
  initial : Out,
  cont : (Out) -> Bool,
  f : (Out, In) -> Out,
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, _scope) => {
    let mut acc = initial
    if !cont(acc) {
      return @Concurrent.Outcome::Success((acc, []))
    }
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            acc = f(acc, chunk[i])
            if !cont(acc) {
              return @Concurrent.Outcome::Success(
                (acc, slice_from(chunk, i + 1)),
              )
            }
          }
        End => return @Concurrent.Outcome::Success((acc, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Fold elements left-to-right from `initial`, stopping (even mid-chunk) as soon
/// as `cont(acc)` is `false` after an element; the rest of that chunk is
/// leftover (Effect `Sink.fold`). `cont` is not checked on `initial`, so at
/// least one element is consumed when there is one; use `reduce_while` to check
/// the initial state too, or `reduce` to fold everything.
pub fn[Out, In, E] Sink::fold(
  initial : Out,
  cont : (Out) -> Bool,
  f : (Out, In) -> Out,
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, _scope) => {
    let mut acc = initial
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            acc = f(acc, chunk[i])
            if !cont(acc) {
              return @Concurrent.Outcome::Success(
                (acc, slice_from(chunk, i + 1)),
              )
            }
          }
        End => return @Concurrent.Outcome::Success((acc, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Fold at most `max` elements left-to-right from `initial`, stopping early when
/// upstream ends; the rest of the last chunk is leftover (Effect `Sink.foldUntil`).
/// A `max` of zero or less consumes nothing and returns `initial`.
pub fn[Out, In, E] Sink::fold_until(
  initial : Out,
  max : Int32,
  f : (Out, In) -> Out,
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, _scope) => {
    let mut acc = initial
    if max <= 0 {
      return @Concurrent.Outcome::Success((acc, []))
    }
    let mut consumed = 0
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            acc = f(acc, chunk[i])
            consumed += 1
            if consumed >= max {
              return @Concurrent.Outcome::Success(
                (acc, slice_from(chunk, i + 1)),
              )
            }
          }
        End => return @Concurrent.Outcome::Success((acc, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Execute async action `f(elem)` on each element in order, halting immediately on
/// the first non-success `Outcome` or cancellation.
pub fn[In, E] Sink::for_each(
  f : async (In) -> @Concurrent.Outcome[Unit, E],
) -> Sink[Unit, In, E] {
  Sink::new((pull, _scope) => {
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for x in chunk {
            if @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                UserRequested("Sink::for_each cancelled"),
              )
            }
            let out : @Concurrent.Outcome[Unit, E] = match
              (@async.handle_cancellation(() => f(x)) catch {
                err =>
                  Some(
                    @Concurrent.Outcome::Defect({
                      message: "Sink::for_each raised: \{@debug.to_string(err)}",
                      location: "Sink::for_each",
                    }),
                  )
              }) {
              Some(o) => o
              None =>
                @Concurrent.Outcome::Interrupted(
                  UserRequested("Sink::for_each cancelled"),
                )
            }
            match out {
              Success(_) => ()
              other => return other
            }
          }
        End => return @Concurrent.Outcome::Success(())
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Collect at most `n` elements and stop immediately without pulling further chunks.
pub fn[In, E] Sink::take(n : Int32) -> Sink[Array[In], In, E] {
  sink_with_leftover((pull, _scope) => {
    if n <= 0 {
      return @Concurrent.Outcome::Success(([], []))
    }
    let out : Array[In] = Array(capacity=n)
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            out.push(chunk[i])
            if out.length() >= n {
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
/// Sum all `Int32` elements emitted by the stream.
pub fn[E] Sink::sum_int() -> Sink[Int32, Int32, E] {
  sink_fold_all(0, (acc, x) => acc + x)
}

///|
/// Sum all `Int64` elements emitted by the stream.
pub fn[E] Sink::sum_int64() -> Sink[Int64, Int64, E] {
  sink_fold_all(0L, (acc, x) => acc + x)
}

///|
/// Sum all `Double` elements emitted by the stream.
pub fn[E] Sink::sum_double() -> Sink[Double, Double, E] {
  sink_fold_all(0.0, (acc, x) => acc + x)
}

///|
/// Return `true` if every element satisfies `pred`, short-circuiting on the first `false`.
pub fn[In, E] Sink::every(pred : (In) -> Bool) -> Sink[Bool, In, E] {
  Sink::fold(true, ok => ok, (_acc, x) => pred(x))
}

///|
/// Return `true` if at least one element satisfies `pred`, short-circuiting on the first `true`.
pub fn[In, E] Sink::some(pred : (In) -> Bool) -> Sink[Bool, In, E] {
  Sink::fold(false, found => !found, (_acc, x) => pred(x))
}

///|
/// Return `true` if `target` appears in the stream, short-circuiting on the first match.
pub fn[In : Eq, E] Sink::contains(target : In) -> Sink[Bool, In, E] {
  Sink::some(x => x == target)
}

///|
/// Invoke async callback `f` on every emitted non-empty chunk until upstream completes or `f` fails.
#alias(for_each_array)
pub fn[In, E] Sink::for_each_chunk(
  f : async (ArrayView[In]) -> @Concurrent.Outcome[Unit, E],
) -> Sink[Unit, In, E] {
  Sink::new((pull, _scope) => {
    for ;; {
      match pull.next() {
        Emit(chunk) => {
          if chunk.is_empty() {
            continue
          }
          let out = match
            (@async.handle_cancellation(() => f(chunk[:])) catch {
              err =>
                Some(
                  @Concurrent.Outcome::Defect({
                    message: "Sink::for_each_chunk raised: \{@debug.to_string(err)}",
                    location: "Sink::for_each_chunk",
                  }),
                )
            }) {
            Some(o) => o
            None =>
              @Concurrent.Outcome::Interrupted(
                UserRequested("Sink::for_each_chunk cancelled"),
              )
          }
          if !out.is_success() {
            return out
          }
        }
        End => return @Concurrent.Outcome::Success(())
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Invoke async predicate `f` on each element, stopping cleanly as soon as `f(x)` yields `Success(false)`.
pub fn[In, E] Sink::for_each_while(
  f : async (In) -> @Concurrent.Outcome[Bool, E],
) -> Sink[Unit, In, E] {
  sink_with_leftover((pull, _scope) => {
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            let x = chunk[i]
            let out = match
              (@async.handle_cancellation(() => f(x)) catch {
                err =>
                  Some(
                    @Concurrent.Outcome::Defect({
                      message: "Sink::for_each_while raised: \{@debug.to_string(err)}",
                      location: "Sink::for_each_while",
                    }),
                  )
              }) {
              Some(o) => o
              None =>
                @Concurrent.Outcome::Interrupted(
                  UserRequested("Sink::for_each_while cancelled"),
                )
            }
            match out {
              Success(true) => ()
              Success(false) =>
                return @Concurrent.Outcome::Success(
                  ((), slice_from(chunk, i + 1)),
                )
              Failure(e) => return @Concurrent.Outcome::Failure(e)
              FailureWithCleanup(e, cs) =>
                return @Concurrent.Outcome::FailureWithCleanup(e, cs)
              Interrupted(r) => return @Concurrent.Outcome::Interrupted(r)
              InterruptedWithCleanup(r, cs) =>
                return @Concurrent.Outcome::InterruptedWithCleanup(r, cs)
              Defect(d) => return @Concurrent.Outcome::Defect(d)
            }
          }
        End => return @Concurrent.Outcome::Success(((), []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Drop leading elements while `pred` holds, then stop and return `()`,
/// preserving the first element failing `pred` (and remaining chunk elements) as leftovers.
pub fn[In, E] Sink::drop_while(pred : (In) -> Bool) -> Sink[Unit, In, E] {
  sink_with_leftover((pull, _scope) => {
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            if !pred(chunk[i]) {
              return @Concurrent.Outcome::Success(((), slice_from(chunk, i)))
            }
          }
        End => return @Concurrent.Outcome::Success(((), []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Construct a `Sink` that immediately terminates with a `Defect`.
pub fn[Out, In, E] Sink::die(
  message : String,
  location~ : String = "Sink::die",
) -> Sink[Out, In, E] {
  Sink::new((_pull, _scope) => {
    @Concurrent.Outcome::Defect({ message, location, })
  })
}

///|
/// Transform typed domain errors produced by this `Sink` via `f`.
pub fn[Out, In, E, E2] Sink::map_error(
  self : Sink[Out, In, E],
  f : (E) -> E2,
) -> Sink[Out, In, E2] {
  sink_with_leftover((pull, scope) => {
    let lifted : Pull[In, E] = Pull::new(() => {
      match pull.next() {
        Emit(c) => Emit(c)
        End => End
        Halt(cause) => Halt(recast_non_fail_cause(cause))
      }
    })
    (self.consume_fn)(lifted, scope).map_error(f)
  })
}

///|
/// Fall back to `fallback()` when `self` fails with a typed domain error.
pub fn[Out, In, E] Sink::or_else(
  self : Sink[Out, In, E],
  fallback : () -> Sink[Out, In, E],
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, scope) => {
    match (self.consume_fn)(pull, scope) {
      Failure(_) | FailureWithCleanup(_, _) =>
        (fallback().consume_fn)(pull, scope)
      other => other
    }
  })
}

///|
/// Construct a `Sink[Out, In, E]` from a terminal consumer `Channel`.
pub fn[Out, In, E] Sink::from_channel(
  channel : Channel[Unit, In, E, E, Out, Unit],
) -> Sink[Out, In, E] {
  channel.to_sink()
}

///|
/// Lift this `Sink[Out, In, E]` into a terminal consumer `Channel[Unit, In, E, E, Out, Unit]`.
pub fn[Out, In, E] Sink::to_channel(
  self : Sink[Out, In, E],
) -> Channel[Unit, In, E, E, Out, Unit] {
  Channel::from_pull((scope, _group, input) => {
    let done : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[Unit, E, Out] noraise {
      if done.val {
        return Halt(
          @Concurrent.Cause::die({
            message: "Sink::to_channel pulled after completion",
            location: "Sink::to_channel",
          }),
        )
      }
      done.val = true
      let pull : Pull[In, E] = Pull::new(() => {
        match input.next() {
          Emit(chunk) => Emit(chunk)
          Done(_) => End
          Halt(cause) => Halt(cause)
        }
      })
      let out = match
        (@async.handle_cancellation(() => self.run_discard_leftover(pull, scope)) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "Sink::to_channel raised: \{@debug.to_string(err)}",
                location: "Sink::to_channel",
              }),
            )
        }) {
        Some(o) => o
        None =>
          @Concurrent.Outcome::Interrupted(
            UserRequested("Sink::to_channel cancelled"),
          )
      }
      match out {
        Success(v) => Done(v)
        other =>
          match @Concurrent.Exit::from_outcome(other) {
            ExitFailure(cause) => Halt(cause)
            ExitSuccess(_) =>
              Halt(
                @Concurrent.Cause::die({
                  message: "unreachable",
                  location: "Sink::to_channel",
                }),
              )
          }
      }
    }
  })
}

///|
/// Concatenate `String` elements separated by `sep` using `StringBuilder`.
pub fn[E] Sink::mk_string(sep : String) -> Sink[String, String, E] {
  Sink::new((pull, _scope) => {
    let sb = StringBuilder()
    let mut first = true
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for s in chunk {
            if !first {
              sb.write_string(sep)
            }
            first = false
            sb.write_string(s)
          }
        End => return @Concurrent.Outcome::Success(sb.to_string())
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Transform the final output value of this `Sink` via `f : (Out) -> Out2`.
pub fn[Out, Out2, In, E] Sink::map(
  self : Sink[Out, In, E],
  f : (Out) -> Out2,
) -> Sink[Out2, In, E] {
  sink_with_leftover((pull, scope) => {
    (self.consume_fn)(pull, scope).map(pair => (f(pair.0), pair.1))
  })
}

///|
/// Adapt this `Sink` to accept `In2` inputs by mapping each incoming element via `f : (In2) -> In`.
#alias(map_input)
pub fn[Out, In, In2, E] Sink::contramap(
  self : Sink[Out, In, E],
  f : (In2) -> In,
) -> Sink[Out, In2, E] {
  Sink::new((pull, scope) => {
    let mapped_pull = Pull::new(() => {
      match pull.next() {
        Emit(chunk) => {
          let out : Array[In] = Array(capacity=chunk.length())
          for x in chunk {
            out.push(f(x))
          }
          Emit(out)
        }
        End => End
        Halt(c) => Halt(c)
      }
    })
    self.run_discard_leftover(mapped_pull, scope)
  })
}

///|
/// Construct a `Sink` that immediately succeeds with `value` without pulling any elements.
pub fn[Out, In, E] Sink::succeed(value : Out) -> Sink[Out, In, E] {
  Sink::new((_pull, _scope) => @Concurrent.Outcome::Success(value))
}

///|
/// Construct a `Sink` that immediately fails with typed domain error `err` without pulling.
pub fn[Out, In, E] Sink::fail(err : E) -> Sink[Out, In, E] {
  Sink::new((_pull, _scope) => @Concurrent.Outcome::Failure(err))
}

///|
/// Construct a `Sink` that immediately halts with lossless `@Concurrent.Cause[E]`.
pub fn[Out, In, E] Sink::fail_cause(
  cause : @Concurrent.Cause[E],
) -> Sink[Out, In, E] {
  Sink::new((_pull, _scope) => @Concurrent.Outcome::from_cause(cause))
}

///|
/// Run `self`, then feed the remaining unconsumed stream elements into `f(out)`.
/// Uses element-level chunk buffering and preserves unconsumed leftovers from
/// both `self` and `f(out)` across chunk boundaries and nested `flat_map`s.
pub fn[Out, Out2, In, E] Sink::flat_map(
  self : Sink[Out, In, E],
  f : (Out) -> Sink[Out2, In, E],
) -> Sink[Out2, In, E] {
  sink_with_leftover((pull, scope) => {
    match (self.consume_fn)(pull, scope) {
      Success((out, first_leftover)) => {
        let emitted : Ref[Bool] = { val: first_leftover.is_empty(), }
        let next_pull : Pull[In, E] = if emitted.val {
          pull
        } else {
          Pull::new(() => {
            if !emitted.val {
              emitted.val = true
              Emit(first_leftover)
            } else {
              pull.next()
            }
          })
        }
        match (f(out).consume_fn)(next_pull, scope) {
          Success((out2, second_leftover)) => {
            let combined = if emitted.val {
              second_leftover
            } else {
              let out_left : Array[In] = Array(
                capacity=first_leftover.length() + second_leftover.length(),
              )
              for x in first_leftover {
                out_left.push(x)
              }
              for x in second_leftover {
                out_left.push(x)
              }
              out_left
            }
            @Concurrent.Outcome::Success((out2, combined))
          }
          Failure(e) => @Concurrent.Outcome::Failure(e)
          FailureWithCleanup(e, cfs) =>
            @Concurrent.Outcome::FailureWithCleanup(e, cfs)
          Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
          InterruptedWithCleanup(r, cfs) =>
            @Concurrent.Outcome::InterruptedWithCleanup(r, cfs)
          Defect(d) => @Concurrent.Outcome::Defect(d)
        }
      }
      Failure(e) => @Concurrent.Outcome::Failure(e)
      FailureWithCleanup(e, cfs) =>
        @Concurrent.Outcome::FailureWithCleanup(e, cfs)
      Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
      InterruptedWithCleanup(r, cfs) =>
        @Concurrent.Outcome::InterruptedWithCleanup(r, cfs)
      Defect(d) => @Concurrent.Outcome::Defect(d)
    }
  })
}

///|
/// Sequentially run `self` followed by `other` on the remaining elements, returning
/// both outputs as a pair `(Out, Out2)`.
pub fn[Out, Out2, In, E] Sink::zip(
  self : Sink[Out, In, E],
  other : Sink[Out2, In, E],
) -> Sink[(Out, Out2), In, E] {
  self.flat_map(a => other.map(b => (a, b)))
}

///|
/// Sequentially run `self` followed by `other` and combine both outputs via `f`.
pub fn[Out, Out2, Out3, In, E] Sink::zip_with(
  self : Sink[Out, In, E],
  other : Sink[Out2, In, E],
  f : (Out, Out2) -> Out3,
) -> Sink[Out3, In, E] {
  self.zip(other).map(pair => f(pair.0, pair.1))
}

///|
/// Broadcast all incoming stream elements concurrently to both `self` and `other`,
/// returning `(Out, Out2)` when both complete. Fails fast and cancels the sibling
/// sink if either sink fails or is cancelled.
pub fn[Out, Out2, In, E] Sink::zip_concurrent(
  self : Sink[Out, In, E],
  other : Sink[Out2, In, E],
) -> Sink[(Out, Out2), In, E] {
  Sink::new((pull, scope) => {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("Sink::zip_concurrent cancelled"),
      )
    }
    let q1 : @aqueue.Queue[PullStep[In, E]] = @aqueue.Queue(kind=Blocking(16))
    let q2 : @aqueue.Queue[PullStep[In, E]] = @aqueue.Queue(kind=Blocking(16))
    let c1 : Ref[Bool] = { val: false, }
    let c2 : Ref[Bool] = { val: false, }
    let stopped : Ref[Bool] = { val: false, }
    let res1 : Ref[@Concurrent.Outcome[Out, E]?] = { val: None, }
    let res2 : Ref[@Concurrent.Outcome[Out2, E]?] = { val: None, }
    let mk_pull = fn(
      q : @aqueue.Queue[PullStep[In, E]],
      label : String,
    ) -> Pull[In, E] {
      let done : Ref[Bool] = { val: false, }
      Pull::new(() => {
        if done.val {
          return End
        }
        let mut s_opt : PullStep[In, E]? = None
        let mut closed = false
        let st = @async.handle_cancellation(() => s_opt = Some(q.get())) catch {
          _ => {
            closed = true
            Some(())
          }
        }
        if st is None {
          done.val = true
          return Halt(@Concurrent.Cause::interrupt(UserRequested(label)))
        }
        if closed {
          done.val = true
          return End
        }
        match s_opt {
          Some(Emit(c)) => Emit(c)
          Some(End) | None => {
            done.val = true
            End
          }
          Some(Halt(cause)) => {
            done.val = true
            Halt(cause)
          }
        }
      })
    }
    let _ = @async.handle_cancellation(() => {
      @async.with_task_group(group => {
        let pump = group.spawn(no_wait=true, allow_failure=true, () => {
          for ;; {
            if stopped.val || (c1.val && c2.val) || @async.is_being_cancelled() {
              break
            }
            match pull.next() {
              Emit(chunk) =>
                if !chunk.is_empty() {
                  if !c1.val {
                    let ok1 = @async.handle_cancellation(() => {
                      q1.put(Emit(chunk))
                      true
                    }) catch {
                      _ => Some(false)
                    }
                    match ok1 {
                      Some(true) => ()
                      _ => c1.val = true
                    }
                  }
                  if !c2.val {
                    let ok2 = @async.handle_cancellation(() => {
                      q2.put(Emit(chunk))
                      true
                    }) catch {
                      _ => Some(false)
                    }
                    match ok2 {
                      Some(true) => ()
                      _ => c2.val = true
                    }
                  }
                  if c1.val && c2.val {
                    break
                  }
                }
              End => {
                if !c1.val {
                  let _ = @async.handle_cancellation(() => q1.put(End)) catch {
                    _ => None
                  }
                }
                if !c2.val {
                  let _ = @async.handle_cancellation(() => q2.put(End)) catch {
                    _ => None
                  }
                }
                break
              }
              Halt(cause) => {
                if !c1.val {
                  let _ = @async.handle_cancellation(() => q1.put(Halt(cause))) catch {
                    _ => None
                  }
                }
                if !c2.val {
                  let _ = @async.handle_cancellation(() => q2.put(Halt(cause))) catch {
                    _ => None
                  }
                }
                break
              }
            }
          }
        })
        let t1 = group.spawn(no_wait=true, allow_failure=true, () => {
          let s1 = match scope.fork() {
            Ok(s) => s
            Err(msg) => {
              res1.val = Some(
                @Concurrent.Outcome::Interrupted(UserRequested(msg)),
              )
              c1.val = true
              q1.close(clear=true)
              return
            }
          }
          let out = self.run_discard_leftover(
            mk_pull(q1, "Sink::zip_concurrent left cancelled"),
            s1,
          )
          ignore(s1.close_sequential(out.exit_status(), 5000))
          res1.val = Some(out)
          c1.val = true
          q1.close(clear=true)
          if !out.is_success() {
            stopped.val = true
            c2.val = true
            q2.close(clear=true)
          }
        })
        let t2 = group.spawn(no_wait=true, allow_failure=true, () => {
          let s2 = match scope.fork() {
            Ok(s) => s
            Err(msg) => {
              res2.val = Some(
                @Concurrent.Outcome::Interrupted(UserRequested(msg)),
              )
              c2.val = true
              q2.close(clear=true)
              return
            }
          }
          let out = other.run_discard_leftover(
            mk_pull(q2, "Sink::zip_concurrent right cancelled"),
            s2,
          )
          ignore(s2.close_sequential(out.exit_status(), 5000))
          res2.val = Some(out)
          c2.val = true
          q2.close(clear=true)
          if !out.is_success() {
            stopped.val = true
            c1.val = true
            q1.close(clear=true)
          }
        })
        @async.protect_from_cancel(() => {
          ignore(t1.wait())
          ignore(t2.wait())
          stopped.val = true
          q1.close(clear=true)
          q2.close(clear=true)
          pump.cancel()
          ignore(pump.wait())
        }) catch {
          _ => ()
        }
      })
    }) catch {
      _ => None
    }
    match (res1.val, res2.val) {
      (Some(Success(a)), Some(Success(b))) =>
        @Concurrent.Outcome::Success((a, b))
      (Some(o1), _) if !o1.is_success() =>
        @Concurrent.Outcome::from_cause(o1.to_cause())
      (_, Some(o2)) if !o2.is_success() =>
        @Concurrent.Outcome::from_cause(o2.to_cause())
      _ =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("Sink::zip_concurrent cancelled"),
        )
    }
  })
}

///|
/// Race `self` and `other` concurrently on the same stream elements; the first
/// sink to succeed wins immediately and cancels the other sink and pump.
pub fn[Out, In, E] Sink::race(
  self : Sink[Out, In, E],
  other : Sink[Out, In, E],
) -> Sink[Out, In, E] {
  Sink::new((pull, scope) => {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("Sink::race cancelled"),
      )
    }
    let q1 : @aqueue.Queue[PullStep[In, E]] = @aqueue.Queue(kind=Blocking(16))
    let q2 : @aqueue.Queue[PullStep[In, E]] = @aqueue.Queue(kind=Blocking(16))
    let done_q : @aqueue.Queue[@Concurrent.Outcome[Out, E]] = @aqueue.Queue(
      kind=Blocking(2),
    )
    let c1 : Ref[Bool] = { val: false, }
    let c2 : Ref[Bool] = { val: false, }
    let stopped : Ref[Bool] = { val: false, }
    let result_ref : Ref[@Concurrent.Outcome[Out, E]] = {
      val: @Concurrent.Outcome::Interrupted(
        UserRequested("Sink::race cancelled"),
      ),
    }
    let mk_pull = fn(
      q : @aqueue.Queue[PullStep[In, E]],
      label : String,
    ) -> Pull[In, E] {
      let done : Ref[Bool] = { val: false, }
      Pull::new(() => {
        if done.val {
          return End
        }
        let mut s_opt : PullStep[In, E]? = None
        let mut closed = false
        let st = @async.handle_cancellation(() => s_opt = Some(q.get())) catch {
          _ => {
            closed = true
            Some(())
          }
        }
        if st is None {
          done.val = true
          return Halt(@Concurrent.Cause::interrupt(UserRequested(label)))
        }
        if closed {
          done.val = true
          return End
        }
        match s_opt {
          Some(Emit(c)) => Emit(c)
          Some(End) | None => {
            done.val = true
            End
          }
          Some(Halt(cause)) => {
            done.val = true
            Halt(cause)
          }
        }
      })
    }
    let _ = @async.handle_cancellation(() => {
      @async.with_task_group(group => {
        let pump = group.spawn(no_wait=true, allow_failure=true, () => {
          for ;; {
            if stopped.val || (c1.val && c2.val) || @async.is_being_cancelled() {
              break
            }
            match pull.next() {
              Emit(chunk) =>
                if !chunk.is_empty() {
                  if !c1.val {
                    let ok1 = @async.handle_cancellation(() => {
                      q1.put(Emit(chunk))
                      true
                    }) catch {
                      _ => Some(false)
                    }
                    match ok1 {
                      Some(true) => ()
                      _ => c1.val = true
                    }
                  }
                  if !c2.val {
                    let ok2 = @async.handle_cancellation(() => {
                      q2.put(Emit(chunk))
                      true
                    }) catch {
                      _ => Some(false)
                    }
                    match ok2 {
                      Some(true) => ()
                      _ => c2.val = true
                    }
                  }
                  if c1.val && c2.val {
                    break
                  }
                }
              End => {
                if !c1.val {
                  let _ = @async.handle_cancellation(() => q1.put(End)) catch {
                    _ => None
                  }
                }
                if !c2.val {
                  let _ = @async.handle_cancellation(() => q2.put(End)) catch {
                    _ => None
                  }
                }
                break
              }
              Halt(cause) => {
                if !c1.val {
                  let _ = @async.handle_cancellation(() => q1.put(Halt(cause))) catch {
                    _ => None
                  }
                }
                if !c2.val {
                  let _ = @async.handle_cancellation(() => q2.put(Halt(cause))) catch {
                    _ => None
                  }
                }
                break
              }
            }
          }
        })
        let t1 = group.spawn(no_wait=true, allow_failure=true, () => {
          let s1 = match scope.fork() {
            Ok(s) => s
            Err(msg) => {
              c1.val = true
              q1.close(clear=true)
              let _ = @async.handle_cancellation(() => {
                done_q.put(@Concurrent.Outcome::Interrupted(UserRequested(msg)))
              }) catch {
                _ => None
              }
              return
            }
          }
          let out = self.run_discard_leftover(
            mk_pull(q1, "Sink::race left cancelled"),
            s1,
          )
          ignore(s1.close_sequential(out.exit_status(), 5000))
          c1.val = true
          q1.close(clear=true)
          let _ = @async.handle_cancellation(() => done_q.put(out)) catch {
            _ => None
          }
        })
        let t2 = group.spawn(no_wait=true, allow_failure=true, () => {
          let s2 = match scope.fork() {
            Ok(s) => s
            Err(msg) => {
              c2.val = true
              q2.close(clear=true)
              let _ = @async.handle_cancellation(() => {
                done_q.put(@Concurrent.Outcome::Interrupted(UserRequested(msg)))
              }) catch {
                _ => None
              }
              return
            }
          }
          let out = other.run_discard_leftover(
            mk_pull(q2, "Sink::race right cancelled"),
            s2,
          )
          ignore(s2.close_sequential(out.exit_status(), 5000))
          c2.val = true
          q2.close(clear=true)
          let _ = @async.handle_cancellation(() => done_q.put(out)) catch {
            _ => None
          }
        })
        let first_opt : @Concurrent.Outcome[Out, E]? = @async.handle_cancellation(() => {
            done_q.get()
          },
        ) catch {
          _ => None
        }
        match first_opt {
          Some(Success(v)) => result_ref.val = @Concurrent.Outcome::Success(v)
          Some(first_fail) => {
            let second_opt : @Concurrent.Outcome[Out, E]? = @async.handle_cancellation(() => {
                done_q.get()
              },
            ) catch {
              _ => None
            }
            match second_opt {
              Some(Success(v)) =>
                result_ref.val = @Concurrent.Outcome::Success(v)
              Some(_) => result_ref.val = first_fail
              None =>
                if @async.is_being_cancelled() {
                  result_ref.val = @Concurrent.Outcome::Interrupted(
                    UserRequested("Sink::race cancelled"),
                  )
                } else {
                  result_ref.val = first_fail
                }
            }
          }
          None => ()
        }
        stopped.val = true
        c1.val = true
        c2.val = true
        q1.close(clear=true)
        q2.close(clear=true)
        done_q.close(clear=true)
        t1.cancel()
        t2.cancel()
        pump.cancel()
        @async.protect_from_cancel(() => {
          ignore(t1.wait()) catch {
            _ => ()
          }
          ignore(t2.wait()) catch {
            _ => ()
          }
          ignore(pump.wait()) catch {
            _ => ()
          }
        }) catch {
          _ => ()
        }
      })
    }) catch {
      _ => None
    }
    result_ref.val
  })
}

///|
/// Filter incoming elements before passing them to `self`, discarding any element
/// for which `predicate(x)` returns `false`.
pub fn[Out, In, E] Sink::filter_input(
  self : Sink[Out, In, E],
  predicate : (In) -> Bool,
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, scope) => {
    let filtered = Pull::new(() => {
      for ;; {
        match pull.next() {
          Emit(chunk) => {
            let out : Array[In] = []
            for x in chunk {
              if predicate(x) {
                out.push(x)
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          End => return End
          Halt(c) => return Halt(c)
        }
      }
    })
    (self.consume_fn)(filtered, scope)
  })
}

///|
/// Adapt this `Sink` to accept `In2` inputs by mapping each incoming chunk via
/// `f : (ArrayView[In2]) -> Array[In]`.
#alias(map_input_array)
pub fn[Out, In, In2, E] Sink::contramap_chunks(
  self : Sink[Out, In, E],
  f : (ArrayView[In2]) -> Array[In],
) -> Sink[Out, In2, E] {
  Sink::new((pull, scope) => {
    let mapped = Pull::new(() => {
      for ;; {
        match pull.next() {
          Emit(chunk) => {
            let out = f(chunk[:])
            if !out.is_empty() {
              return Emit(out)
            }
          }
          End => return End
          Halt(c) => return Halt(c)
        }
      }
    })
    self.run_discard_leftover(mapped, scope)
  })
}

///|
/// Collect at most `n` elements into an `Array[In]` and stop immediately.
pub fn[In, E] Sink::collect_all_n(n : Int32) -> Sink[Array[In], In, E] {
  Sink::take(n)
}

///|
/// Collect the longest prefix of elements satisfying `predicate` (Effect
/// `Sink.takeWhile`). The first element failing `predicate` is consumed and
/// dropped; the rest of its chunk is leftover. Use `collect_all_while` to keep
/// the boundary element as leftover instead.
pub fn[In, E] Sink::take_while(
  predicate : (In) -> Bool,
) -> Sink[Array[In], In, E] {
  sink_with_leftover((pull, _scope) => {
    let out : Array[In] = []
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            let x = chunk[i]
            if !predicate(x) {
              return @Concurrent.Outcome::Success(
                (out, slice_from(chunk, i + 1)),
              )
            }
            out.push(x)
          }
        End => return @Concurrent.Outcome::Success((out, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Collect elements into an `Array[In]` while `predicate(x)` returns `true`,
/// stopping immediately upon encountering the first element where `predicate(x)` is `false`,
/// and preserving that boundary element (plus any remaining chunk elements) as leftovers.
pub fn[In, E] Sink::collect_all_while(
  predicate : (In) -> Bool,
) -> Sink[Array[In], In, E] {
  sink_with_leftover((pull, _scope) => {
    let out : Array[In] = []
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            let x = chunk[i]
            if !predicate(x) {
              return @Concurrent.Outcome::Success((out, slice_from(chunk, i)))
            }
            out.push(x)
          }
        End => return @Concurrent.Outcome::Success((out, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Fold elements left-to-right starting from `initial` while the cumulative cost
/// computed by `cost_fn(x)` remains `<= max_weight`, stopping immediately before
/// accepting any element that would exceed `max_weight` (preserving it as leftover).
pub fn[Out, In, E] Sink::fold_weighted(
  initial : Out,
  max_weight : Int64,
  cost_fn : (In) -> Int64,
  f : (Out, In) -> Out,
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, _scope) => {
    let mut acc = initial
    let mut weight = 0L
    if max_weight <= 0L {
      return @Concurrent.Outcome::Success((acc, []))
    }
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            let x = chunk[i]
            let raw_cost = cost_fn(x)
            let cost = if raw_cost < 0L { 0L } else { raw_cost }
            if weight + cost > max_weight {
              return @Concurrent.Outcome::Success((acc, slice_from(chunk, i)))
            }
            weight = weight + cost
            acc = f(acc, x)
          }
        End => return @Concurrent.Outcome::Success((acc, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Asynchronously fold elements left-to-right from `initial` via `f(acc, x)`,
/// halting immediately on the first non-success `Outcome` or cancellation.
pub fn[Out, In, E] Sink::fold_async(
  initial : Out,
  f : async (Out, In) -> @Concurrent.Outcome[Out, E],
) -> Sink[Out, In, E] {
  Sink::new((pull, _scope) => {
    let mut acc = initial
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for x in chunk {
            if @async.is_being_cancelled() {
              return @Concurrent.Outcome::Interrupted(
                UserRequested("Sink::fold_async cancelled"),
              )
            }
            let out : @Concurrent.Outcome[Out, E] = match
              (@async.handle_cancellation(() => f(acc, x)) catch {
                err =>
                  Some(
                    @Concurrent.Outcome::Defect({
                      message: "Sink::fold_async raised: \{@debug.to_string(err)}",
                      location: "Sink::fold_async",
                    }),
                  )
              }) {
              Some(o) => o
              None =>
                @Concurrent.Outcome::Interrupted(
                  UserRequested("Sink::fold_async cancelled"),
                )
            }
            match out {
              Success(next) => acc = next
              other => return other
            }
          }
        End => return @Concurrent.Outcome::Success(acc)
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Drain all stream elements and return the elapsed `@Concurrent.Duration` measured
/// via `clock` (defaults to live clock).
pub fn[In, E] Sink::timed(
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> Sink[@Concurrent.Duration, In, E] {
  Sink::new((pull, _scope) => {
    let start_ms = clock.now_ms()
    for ;; {
      match pull.next() {
        Emit(_) => ()
        End => {
          let elapsed = clock.now_ms() - start_ms
          let clamped = if elapsed < 0L { 0L } else { elapsed }
          return @Concurrent.Outcome::Success(
            @Concurrent.Duration::millis(clamped),
          )
        }
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Construct a `Sink` that offers every incoming element to `@State.Enqueue[In, E]`.
/// When `end_on_complete` is `true` (default), signals `enqueue.end()` on `End`
/// and `enqueue.fail_cause(cause)` on `Halt`.
pub fn[In, E] Sink::from_queue(
  enqueue : @State.Enqueue[In, E],
  end_on_complete~ : Bool = true,
) -> Sink[Unit, In, E] {
  Sink::new((pull, _scope) => {
    for ;; {
      if @async.is_being_cancelled() {
        let cause : @Concurrent.Cause[E] = @Concurrent.Cause::interrupt(
          UserRequested("Sink::from_queue cancelled"),
        )
        if end_on_complete {
          ignore(enqueue.fail_cause(cause))
        }
        return @Concurrent.Outcome::from_cause(cause)
      }
      match pull.next() {
        Emit(chunk) =>
          for x in chunk {
            if !enqueue.offer(x) {
              if @async.is_being_cancelled() {
                return @Concurrent.Outcome::Interrupted(
                  UserRequested("Sink::from_queue offer cancelled"),
                )
              }
              // Rejected by a still-open `Dropping` queue: the element is dropped.
              if enqueue.is_open() {
                continue
              }
              return @Concurrent.Outcome::Success(())
            }
          }
        End => {
          if end_on_complete {
            ignore(enqueue.end())
          }
          return @Concurrent.Outcome::Success(())
        }
        Halt(cause) => {
          if end_on_complete {
            ignore(enqueue.fail_cause(cause))
          }
          return @Concurrent.Outcome::from_cause(cause)
        }
      }
    }
  })
}

///|
/// Construct a `Sink` that publishes every incoming element into `@State.BackpressurePubSub[In]`.
pub fn[In, E] Sink::from_pubsub(
  pubsub : @State.BackpressurePubSub[In],
) -> Sink[Unit, In, E] {
  Sink::new((pull, _scope) => {
    for ;; {
      if @async.is_being_cancelled() {
        return @Concurrent.Outcome::Interrupted(
          UserRequested("Sink::from_pubsub cancelled"),
        )
      }
      match pull.next() {
        Emit(chunk) =>
          for x in chunk {
            if !pubsub.publish(x) {
              if @async.is_being_cancelled() {
                return @Concurrent.Outcome::Interrupted(
                  UserRequested("Sink::from_pubsub publish cancelled"),
                )
              }
              // Rejected by a still-open `Dropping` hub: the element is dropped.
              if pubsub.is_open() {
                continue
              }
              return @Concurrent.Outcome::Success(())
            }
          }
        End => return @Concurrent.Outcome::Success(())
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Split incoming `String` chunks into logical lines separated by `\n`, `\r`, or
/// `\r\n` (including `\r\n` split across adjacent chunks) and collect them into `Array[String]`.
pub fn[E] Sink::split_lines() -> Sink[Array[String], String, E] {
  Sink::new((pull, _scope) => {
    let lines : Array[String] = []
    let sb = StringBuilder()
    let mut has_buf = false
    let mut mid_crlf = false
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for s in chunk {
            let len = s.length()
            if len == 0 {
              continue
            }
            let mut i = 0
            if mid_crlf {
              if s[0] == 10 {
                i = 1
              }
              mid_crlf = false
            }
            let mut seg_start = i
            while i < len {
              let cu = s[i]
              if cu == 10 || cu == 13 {
                if i > seg_start {
                  sb.write_view(s[seg_start:i])
                }
                lines.push(sb.to_string())
                sb.reset()
                has_buf = false
                if cu == 13 {
                  if i + 1 < len {
                    if s[i + 1] == 10 {
                      i = i + 2
                    } else {
                      i = i + 1
                    }
                  } else {
                    mid_crlf = true
                    i = len
                  }
                } else {
                  i = i + 1
                }
                seg_start = i
              } else {
                i = i + 1
              }
            }
            if seg_start < len {
              sb.write_view(s[seg_start:len])
              has_buf = true
            }
          }
        End => {
          if has_buf {
            lines.push(sb.to_string())
          }
          return @Concurrent.Outcome::Success(lines)
        }
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Run this `Stream[A, E]` into `sink` inside a fresh managed `AsyncScope` and
/// `TaskGroup`, returning both the lossless `Outcome[Out, E]` and flat `Cause[E]`.
pub async fn[A, E, Out] Stream::run_with_cause(
  self : Stream[A, E],
  sink : Sink[Out, A, E],
) -> (@Concurrent.Outcome[Out, E], @Concurrent.Cause[E]) noraise {
  if @async.is_being_cancelled() {
    let out : @Concurrent.Outcome[Out, E] = @Concurrent.Outcome::Interrupted(
      UserRequested("Stream::run cancelled before start"),
    )
    return (out, out.to_cause())
  }
  let scope = @Async.AsyncScope::new()
  let primary_ref : Ref[@Concurrent.Outcome[Out, E]] = {
    val: @Concurrent.Outcome::Interrupted(
      UserRequested("Stream::run cancelled"),
    ),
  }
  let cleanup_ref : Ref[Array[@Concurrent.CleanupFailure]] = { val: [], }
  let halt_ref : Ref[@Concurrent.Cause[E]?] = { val: None, }
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let body_status = @async.handle_cancellation(() => {
        let raw = self.to_pull(scope, group)
        let pull : Pull[A, E] = Pull::new(() => {
          let step = raw.next()
          if step is Halt(c) {
            halt_ref.val = Some(c)
          }
          step
        })
        primary_ref.val = sink.run_discard_leftover(pull, scope)
      }) catch {
        err => {
          primary_ref.val = @Concurrent.Outcome::Defect({
            message: "Stream::run raised: \{@debug.to_string(err)}",
            location: "Stream::run",
          })
          Some(())
        }
      }
      if body_status is None {
        primary_ref.val = @Concurrent.Outcome::Interrupted(
          UserRequested("Stream::run cancelled"),
        )
      }
      cleanup_ref.val = scope.close_sequential(
        primary_ref.val.exit_status(),
        5000,
      )
    })
  }) catch {
    err => {
      if primary_ref.val.is_success() {
        primary_ref.val = @Concurrent.Outcome::Defect({
          message: "Stream::run task group raised: \{@debug.to_string(err)}",
          location: "Stream::run",
        })
      }
      Some(())
    }
  }
  if !scope.is_closed() {
    let extra = scope.close_sequential(primary_ref.val.exit_status(), 5000)
    for cf in extra {
      cleanup_ref.val.push(cf)
    }
  }
  let primary = primary_ref.val
  let cleanup_failures = cleanup_ref.val
  // `Outcome` keeps only the primary reason; when the sink merely relayed the
  // upstream halt, report the full upstream cause (parallel failures included).
  let mut cause = match halt_ref.val {
    Some(up) if (primary.is_failure() && up.find_fail() is Some(_)) ||
      (primary.is_defect() && up.find_die() is Some(_)) ||
      (primary.is_interrupted() && up.has_interrupt()) => up
    _ => primary.to_cause()
  }
  for cf in cleanup_failures {
    cause = cause.append_reason(Cleanup(cf))
  }
  let final_out = primary.attach_cleanup_failures(
    cleanup_failures[:],
    location="Stream::run",
  )
  (final_out, cause)
}

///|
/// Run this `Stream[A, E]` into `sink` inside a fresh managed `AsyncScope` and
/// `TaskGroup`, guaranteeing deterministic teardown of all stream resources and
/// background producer fibers before returning.
pub async fn[A, E, Out] Stream::run(
  self : Stream[A, E],
  sink : Sink[Out, A, E],
) -> @Concurrent.Outcome[Out, E] noraise {
  let (out, _) = self.run_with_cause(sink)
  out
}

///|
/// Run this stream and collect all emitted elements into an `Array[A]`.
pub async fn[A, E] Stream::run_collect(
  self : Stream[A, E],
) -> @Concurrent.Outcome[Array[A], E] noraise {
  self.run(Sink::collect_all())
}

///|
/// Run this stream for its side effects, discarding all emitted elements.
pub async fn[A, E] Stream::run_drain(
  self : Stream[A, E],
) -> @Concurrent.Outcome[Unit, E] noraise {
  self.run(Sink::drain())
}

///|
/// Run this stream and return the total count of emitted elements.
pub async fn[A, E] Stream::run_count(
  self : Stream[A, E],
) -> @Concurrent.Outcome[Int32, E] noraise {
  self.run(Sink::count())
}

///|
/// Run this stream and return the first emitted element (`Some(a)`), or `None` if empty.
pub async fn[A, E] Stream::run_head(
  self : Stream[A, E],
) -> @Concurrent.Outcome[A?, E] noraise {
  self.run(Sink::head())
}

///|
/// Run this stream and return the last emitted element (`Some(a)`), or `None` if empty.
pub async fn[A, E] Stream::run_last(
  self : Stream[A, E],
) -> @Concurrent.Outcome[A?, E] noraise {
  self.run(Sink::last())
}

///|
/// Run this stream and fold all emitted elements left-to-right from `initial`.
pub async fn[A, E, Out] Stream::run_fold(
  self : Stream[A, E],
  initial : Out,
  f : (Out, A) -> Out,
) -> @Concurrent.Outcome[Out, E] noraise {
  self.run(sink_fold_all(initial, f))
}

///|
/// Run this stream and execute async effect `f` on every emitted element in order.
pub async fn[A, E] Stream::run_for_each(
  self : Stream[A, E],
  f : async (A) -> @Concurrent.Outcome[Unit, E],
) -> @Concurrent.Outcome[Unit, E] noraise {
  self.run(Sink::for_each(f))
}
