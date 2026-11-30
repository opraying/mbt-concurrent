/// - **Overlay**: raii-async — Composable `Sink[Out, In, E]` consumers and scoped `Stream::run*` executors.

///|
/// Composable asynchronous stream consumer reducing elements of type `In` into a
/// final `@Concurrent.Outcome[Out, E]` inside the stream's `@Async.AsyncScope`.
pub struct Sink[Out, In, E] {
  priv consume_fn : async (Pull[In, E], @Async.AsyncScope) -> @Concurrent.Outcome[
    Out,
    E,
  ]
}

///|
/// Construct a `Sink[Out, In, E]` from a pull-consuming async closure.
pub fn[Out, In, E] Sink::new(
  consume_fn : async (Pull[In, E], @Async.AsyncScope) -> @Concurrent.Outcome[
    Out,
    E,
  ],
) -> Sink[Out, In, E] {
  { consume_fn, }
}

///|
/// Collect all stream elements into an `Array[In]`.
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
  Sink::new((pull, _scope) => {
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          if !chunk.is_empty() {
            return @Concurrent.Outcome::Success(Some(chunk[0]))
          }
        End => return @Concurrent.Outcome::Success(None)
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
/// Fold all elements left-to-right starting from `initial`.
pub fn[Out, In, E] Sink::fold(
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
/// Fold elements left-to-right while `cont(acc)` returns `true`, stopping
/// immediately (even mid-chunk) as soon as `cont(acc)` becomes `false`.
pub fn[Out, In, E] Sink::fold_until(
  initial : Out,
  cont : (Out) -> Bool,
  f : (Out, In) -> Out,
) -> Sink[Out, In, E] {
  Sink::new((pull, _scope) => {
    let mut acc = initial
    if !cont(acc) {
      return @Concurrent.Outcome::Success(acc)
    }
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for x in chunk {
            acc = f(acc, x)
            if !cont(acc) {
              return @Concurrent.Outcome::Success(acc)
            }
          }
        End => return @Concurrent.Outcome::Success(acc)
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
  Sink::new((pull, _scope) => {
    if n <= 0 {
      return @Concurrent.Outcome::Success([])
    }
    let out : Array[In] = Array(capacity=n)
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for x in chunk {
            out.push(x)
            if out.length() >= n {
              return @Concurrent.Outcome::Success(out)
            }
          }
        End => return @Concurrent.Outcome::Success(out)
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Sum all `Int32` elements emitted by the stream.
pub fn[E] Sink::sum_int() -> Sink[Int32, Int32, E] {
  Sink::fold(0, (acc, x) => acc + x)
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
  Sink::new((pull, scope) => (self.consume_fn)(pull, scope).map(f))
}

///|
/// Adapt this `Sink` to accept `In2` inputs by mapping each incoming element via `f : (In2) -> In`.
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
    (self.consume_fn)(mapped_pull, scope)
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
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let body_status = @async.handle_cancellation(() => {
        let pull = self.to_pull(scope, group)
        primary_ref.val = (sink.consume_fn)(pull, scope)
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
  let mut cause = primary.to_cause()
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
  self.run(Sink::fold(initial, f))
}

///|
/// Run this stream and execute async effect `f` on every emitted element in order.
pub async fn[A, E] Stream::run_for_each(
  self : Stream[A, E],
  f : async (A) -> @Concurrent.Outcome[Unit, E],
) -> @Concurrent.Outcome[Unit, E] noraise {
  self.run(Sink::for_each(f))
}
