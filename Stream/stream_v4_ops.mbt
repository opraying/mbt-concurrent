/// - **Overlay**: raii-async — Effect v4 parity `Stream` transformations: effectful take/drop/filter families, chunk-level accumulation, error recovery, lifecycle hooks, and sink peeling.

///|
/// Stateful chunk transformer running over a forked upstream scope. `step`
/// returns the output chunk and whether to keep pulling; when it asks to stop
/// (or upstream ends / halts) the upstream scope is closed immediately.
fn[A, B, E] Stream::transform_chunks(
  self : Stream[A, E],
  step : async (Array[A]) -> Result[(Array[B], Bool), @Concurrent.Cause[E]],
  on_end? : async () -> Result[Array[B], @Concurrent.Cause[E]],
) -> Stream[B, E] {
  Stream::from_pull((scope, group) => {
    let sub : SubPull[A, E] = match SubPull::open(self, scope, group) {
      Ok(s) => s
      Err(cause) => return Pull::halt(cause)
    }
    let finished : Ref[Bool] = { val: false, }
    let pending_halt : Ref[@Concurrent.Cause[E]?] = { val: None, }
    latched_pull(() => {
      if pending_halt.val is Some(cause) {
        pending_halt.val = None
        return Halt(cause)
      }
      for ;; {
        if finished.val {
          return End
        }
        match sub.next() {
          Emit(chunk) =>
            match step(chunk) {
              Ok((out, keep_going)) => {
                if !keep_going {
                  finished.val = true
                  sub.close(Succeeded)
                }
                if !out.is_empty() {
                  return Emit(out)
                }
              }
              Err(cause) => {
                finished.val = true
                sub.close(cause_to_exit_status(cause))
                return Halt(cause)
              }
            }
          End => {
            finished.val = true
            match on_end {
              Some(flush) =>
                match flush() {
                  Ok(out) => if !out.is_empty() { return Emit(out) }
                  Err(cause) => return Halt(cause)
                }
              None => ()
            }
            return End
          }
          Halt(cause) => {
            finished.val = true
            match on_end {
              Some(flush) if !is_cancelled_pull(cause) =>
                match flush() {
                  Ok(out) =>
                    if !out.is_empty() {
                      pending_halt.val = Some(cause)
                      return Emit(out)
                    }
                  Err(flush_cause) => return Halt(flush_cause)
                }
              _ => ()
            }
            return Halt(cause)
          }
        }
      }
    })
  })
}

///|
/// Replace every element with the constant `value`.
#alias(as_)
pub fn[A, B, E] Stream::as_value(
  self : Stream[A, E],
  value : B,
) -> Stream[B, E] {
  self.map(_ => value)
}

///|
/// Transform both channels at once: elements with `on_success` and typed
/// failures with `on_failure`.
pub fn[A, B, E, E2] Stream::map_both(
  self : Stream[A, E],
  on_failure~ : (E) -> E2,
  on_success~ : (A) -> B,
) -> Stream[B, E2] {
  self.map(on_success).map_error(on_failure)
}

///|
/// Transform each upstream chunk with the effectful `f`. A failing `f` halts
/// the stream and closes upstream.
pub fn[A, B, E] Stream::map_array_async(
  self : Stream[A, E],
  f : async (ArrayView[A]) -> @Concurrent.Outcome[Array[B], E],
) -> Stream[B, E] {
  self.transform_chunks(chunk => {
    match run_guarded("Stream::map_array_async", () => f(chunk[:])) {
      Success(out) => Ok((out, true))
      other => Err(other.to_cause())
    }
  })
}

///|
/// Thread state `S` through the stream one chunk at a time: `f(state, chunk)`
/// returns the next state and the elements to emit. `on_halt`, when given, is
/// called with the final state once upstream ends or halts (unless cancelled) and may emit a tail before propagating the halt cause.
pub fn[A, S, B, E] Stream::map_accum_array(
  self : Stream[A, E],
  initial : S,
  f : (S, ArrayView[A]) -> (S, Array[B]),
  on_halt? : (S) -> Array[B],
) -> Stream[B, E] {
  Stream::suspend(() => {
    let state : Ref[S] = { val: initial, }
    let flush : async () -> Result[Array[B], @Concurrent.Cause[E]] = () => {
      match on_halt {
        Some(g) => Ok(g(state.val))
        None => Ok([])
      }
    }
    self.transform_chunks(
      chunk => {
        let (next, out) = f(state.val, chunk[:])
        state.val = next
        Ok((out, true))
      },
      on_end=flush,
    )
  })
}

///|
/// Effectful `map_accum_array`: `f` may suspend and fail.
pub fn[A, S, B, E] Stream::map_accum_array_async(
  self : Stream[A, E],
  initial : S,
  f : async (S, ArrayView[A]) -> @Concurrent.Outcome[(S, Array[B]), E],
  on_halt? : (S) -> Array[B],
) -> Stream[B, E] {
  Stream::suspend(() => {
    let state : Ref[S] = { val: initial, }
    let flush : async () -> Result[Array[B], @Concurrent.Cause[E]] = () => {
      match on_halt {
        Some(g) => Ok(g(state.val))
        None => Ok([])
      }
    }
    self.transform_chunks(
      chunk => {
        match
          run_guarded("Stream::map_accum_array_async", () => {
            f(state.val, chunk[:])
          }) {
          Success((next, out)) => {
            state.val = next
            Ok((out, true))
          }
          other => Err(other.to_cause())
        }
      },
      on_end=flush,
    )
  })
}

///|
/// Emit the running accumulation of all elements seen so far, once per upstream
/// chunk (each emitted array is an independent copy).
pub fn[A, E] Stream::accumulate(self : Stream[A, E]) -> Stream[Array[A], E] {
  let init : Array[A] = []
  self.map_accum_array(init, (acc, chunk) => {
    let combined = acc.copy()
    for x in chunk {
      combined.push(x)
    }
    (combined, [combined.copy()])
  })
}

///|
/// Split the stream into groups separated by elements matching `predicate`.
/// Delimiters are dropped and empty groups are not emitted.
pub fn[A, E] Stream::split(
  self : Stream[A, E],
  predicate : (A) -> Bool,
) -> Stream[Array[A], E] {
  let init : Array[A] = []
  self.map_accum_array(
    init,
    (acc, chunk) => {
      let mut cur = acc
      let out : Array[Array[A]] = []
      for x in chunk {
        if predicate(x) {
          if !cur.is_empty() {
            out.push(cur)
            cur = []
          }
        } else {
          cur.push(x)
        }
      }
      (cur, out)
    },
    on_halt=acc => if acc.is_empty() { [] } else { [acc] },
  )
}

///|
/// Run the whole stream and emit all of its elements as one array.
pub fn[A, E] Stream::collect(self : Stream[A, E]) -> Stream[Array[A], E] {
  Stream::from_async(() => self.run_collect())
}

///|
/// Run this stream for its effects, emitting nothing.
pub fn[A, B, E] Stream::drain(self : Stream[A, E]) -> Stream[B, E] {
  self.transform_chunks(_chunk => Ok(([], true)))
}

///|
/// Take elements while the effectful `predicate` holds; upstream is closed as
/// soon as it returns `false` or fails.
pub fn[A, E] Stream::take_while_async(
  self : Stream[A, E],
  predicate : async (A) -> @Concurrent.Outcome[Bool, E],
) -> Stream[A, E] {
  self.transform_chunks(chunk => {
    let out : Array[A] = []
    for x in chunk {
      match run_guarded("Stream::take_while_async", () => predicate(x)) {
        Success(true) => out.push(x)
        Success(false) => return Ok((out, false))
        other => return Err(other.to_cause())
      }
    }
    Ok((out, true))
  })
}

///|
/// Take elements up to and including the first one for which the effectful
/// `predicate` holds, then close upstream.
pub fn[A, E] Stream::take_until_async(
  self : Stream[A, E],
  predicate : async (A) -> @Concurrent.Outcome[Bool, E],
) -> Stream[A, E] {
  self.transform_chunks(chunk => {
    let out : Array[A] = []
    for x in chunk {
      match run_guarded("Stream::take_until_async", () => predicate(x)) {
        Success(hit) => {
          out.push(x)
          if hit {
            return Ok((out, false))
          }
        }
        other => return Err(other.to_cause())
      }
    }
    Ok((out, true))
  })
}

///|
/// Drop elements while the effectful `predicate` holds, then emit the rest
/// (the predicate is not evaluated again once it has returned `false`).
pub fn[A, E] Stream::drop_while_async(
  self : Stream[A, E],
  predicate : async (A) -> @Concurrent.Outcome[Bool, E],
) -> Stream[A, E] {
  Stream::suspend(() => {
    let dropping : Ref[Bool] = { val: true, }
    self.transform_chunks(chunk => {
      if !dropping.val {
        return Ok((chunk, true))
      }
      let out : Array[A] = []
      for x in chunk {
        if dropping.val {
          match run_guarded("Stream::drop_while_async", () => predicate(x)) {
            Success(true) => ()
            Success(false) => {
              dropping.val = false
              out.push(x)
            }
            other => return Err(other.to_cause())
          }
        } else {
          out.push(x)
        }
      }
      Ok((out, true))
    })
  })
}

///|
/// Drop elements up to and including the first one for which the effectful
/// `predicate` holds, then emit the rest.
pub fn[A, E] Stream::drop_until_async(
  self : Stream[A, E],
  predicate : async (A) -> @Concurrent.Outcome[Bool, E],
) -> Stream[A, E] {
  Stream::suspend(() => {
    let dropping : Ref[Bool] = { val: true, }
    self.transform_chunks(chunk => {
      if !dropping.val {
        return Ok((chunk, true))
      }
      let out : Array[A] = []
      for x in chunk {
        if dropping.val {
          match run_guarded("Stream::drop_until_async", () => predicate(x)) {
            Success(hit) => if hit { dropping.val = false }
            other => return Err(other.to_cause())
          }
        } else {
          out.push(x)
        }
      }
      Ok((out, true))
    })
  })
}

///|
/// Take and transform elements while `f` returns `Some`; the first `None` ends
/// the stream and closes upstream.
pub fn[A, B, E] Stream::take_while_filter(
  self : Stream[A, E],
  f : (A) -> B?,
) -> Stream[B, E] {
  self.transform_chunks(chunk => {
    let out : Array[B] = []
    for x in chunk {
      match f(x) {
        Some(b) => out.push(b)
        None => return Ok((out, false))
      }
    }
    Ok((out, true))
  })
}

///|
/// Drop elements while `f` returns `Some`; from the first `None` on, all
/// elements are emitted unchanged.
pub fn[A, B, E] Stream::drop_while_filter(
  self : Stream[A, E],
  f : (A) -> B?,
) -> Stream[A, E] {
  self.drop_while(x => f(x) is Some(_))
}

///|
/// Effectful `filter_map`: keep the `Some` results of `f`, evaluated one
/// element at a time in order.
pub fn[A, B, E] Stream::filter_map_async(
  self : Stream[A, E],
  f : async (A) -> @Concurrent.Outcome[B?, E],
) -> Stream[B, E] {
  self.transform_chunks(chunk => {
    let out : Array[B] = []
    for x in chunk {
      match run_guarded("Stream::filter_map_async", () => f(x)) {
        Success(Some(b)) => out.push(b)
        Success(None) => ()
        other => return Err(other.to_cause())
      }
    }
    Ok((out, true))
  })
}

///|
/// Suppress consecutive elements that `equivalent` considers equal to the
/// previously emitted element.
pub fn[A, E] Stream::changes_with(
  self : Stream[A, E],
  equivalent : (A, A) -> Bool,
) -> Stream[A, E] {
  Stream::suspend(() => {
    let prev : Ref[A?] = { val: None, }
    self.transform_chunks(chunk => {
      let out : Array[A] = []
      for x in chunk {
        match prev.val {
          Some(p) if equivalent(p, x) => ()
          _ => {
            prev.val = Some(x)
            out.push(x)
          }
        }
      }
      Ok((out, true))
    })
  })
}

///|
/// Effectful `changes_with`.
pub fn[A, E] Stream::changes_with_async(
  self : Stream[A, E],
  equivalent : async (A, A) -> @Concurrent.Outcome[Bool, E],
) -> Stream[A, E] {
  Stream::suspend(() => {
    let prev : Ref[A?] = { val: None, }
    self.transform_chunks(chunk => {
      let out : Array[A] = []
      for x in chunk {
        let same = match prev.val {
          Some(p) =>
            match
              run_guarded("Stream::changes_with_async", () => equivalent(p, x)) {
              Success(b) => b
              other => return Err(other.to_cause())
            }
          None => false
        }
        if !same {
          prev.val = Some(x)
          out.push(x)
        }
      }
      Ok((out, true))
    })
  })
}

///|
/// Flatten a stream of `Take` values: `Chunk` emits its elements, `End` ends
/// the stream (closing upstream) and `Halt` fails it.
pub fn[A, E] Stream::flatten_take(self : Stream[Take[A, E], E]) -> Stream[A, E] {
  Stream::suspend(() => {
    // a `Halt` that follows elements in the same chunk is delivered on the next pull
    let pending : Ref[@Concurrent.Cause[E]?] = { val: None, }
    let flush : async () -> Result[Array[A], @Concurrent.Cause[E]] = () => {
      match pending.val {
        Some(cause) => Err(cause)
        None => Ok([])
      }
    }
    self.transform_chunks(
      takes => {
        if pending.val is Some(cause) {
          return Err(cause)
        }
        let out : Array[A] = []
        for t in takes {
          match t {
            Chunk(arr) =>
              for x in arr {
                out.push(x)
              }
            End => return Ok((out, false))
            Halt(cause) => {
              if out.is_empty() {
                return Err(cause)
              }
              pending.val = Some(cause)
              return Ok((out, true))
            }
          }
        }
        Ok((out, true))
      },
      on_end=flush,
    )
  })
}

///|
/// Flatten a stream of streams. With `max_concurrency <= 1` (default) inner
/// streams run one after another; otherwise up to `max_concurrency` run at once
/// and their output is merged through a buffer of `buffer_size` chunks.
pub fn[A, E] Stream::flatten(
  self : Stream[Stream[A, E], E],
  max_concurrency~ : Int32 = 1,
  buffer_size~ : Int32 = 16,
) -> Stream[A, E] {
  if max_concurrency <= 1 {
    self.flat_map(s => s)
  } else {
    self.flat_map_concurrent(s => s, max_concurrency~, buffer_size~)
  }
}

///|
/// Run each emitted effect and emit its result, with the same concurrency
/// options as `map_async`.
pub fn[A, E] Stream::flatten_async(
  self : Stream[async () -> @Concurrent.Outcome[A, E], E],
  max_concurrency~ : Int32 = 1,
  unordered~ : Bool = false,
) -> Stream[A, E] {
  self.map_async(effect => effect(), max_concurrency~, unordered~)
}

///|
/// Materialise typed failures: elements become `Ok(a)` and a typed failure
/// becomes a final `Err(e)` element. Defects and interruptions still halt.
pub fn[A, E, E2] Stream::result(
  self : Stream[A, E],
) -> Stream[Result[A, E], E2] {
  let lifted : Stream[Result[A, E], E] = self.map(a => Ok(a))
  lifted.catch_all(e => Stream::succeed(Err(e)))
}

///|
/// Cartesian product: for every element of `self`, run `other` and combine
/// each pair with `f`.
pub fn[A, B, C, E] Stream::cross_with(
  self : Stream[A, E],
  other : Stream[B, E],
  f : (A, B) -> C,
) -> Stream[C, E] {
  self.flat_map(a => other.map(b => f(a, b)))
}

///|
/// Cartesian product of two streams as pairs.
pub fn[A, B, E] Stream::cross(
  self : Stream[A, E],
  other : Stream[B, E],
) -> Stream[(A, B), E] {
  self.cross_with(other, (a, b) => (a, b))
}

///|
/// Zip two streams pairwise, keeping only the elements of `self`.
pub fn[A, B, E] Stream::zip_left(
  self : Stream[A, E],
  other : Stream[B, E],
) -> Stream[A, E] {
  self.zip_with(other, (a, _b) => a)
}

///|
/// Zip two streams pairwise, keeping only the elements of `other`.
pub fn[A, B, E] Stream::zip_right(
  self : Stream[A, E],
  other : Stream[B, E],
) -> Stream[B, E] {
  self.zip_with(other, (_a, b) => b)
}

///|
/// Combine the latest elements of both streams with `f` whenever either emits.
pub fn[A, B, C, E] Stream::zip_latest_with(
  self : Stream[A, E],
  other : Stream[B, E],
  f : (A, B) -> C,
) -> Stream[C, E] {
  self.zip_latest(other).map(pair => f(pair.0, pair.1))
}

///|
/// Emit `start`, then the elements separated by `middle`, then `end`.
pub fn[A, E] Stream::intersperse_affixes(
  self : Stream[A, E],
  start~ : A,
  middle~ : A,
  end~ : A,
) -> Stream[A, E] {
  Stream::succeed(start)
  .concat(self.intersperse(middle))
  .concat(Stream::succeed(end))
}

///|
/// Run the stream only if the effectful `condition` yields `true`; otherwise emit
/// nothing. A failing `condition` fails the stream.
pub fn[A, E] Stream::when(
  self : Stream[A, E],
  condition : async () -> @Concurrent.Outcome[Bool, E],
) -> Stream[A, E] {
  Stream::unwrap(() => {
    condition().map(pass => if pass { self } else { Stream::empty() })
  })
}

///|
/// Repeat this stream forever. Every repetition runs in its own forked scope
/// that is closed before the next one starts; a failure ends the repetition.
pub fn[A, E] Stream::forever(self : Stream[A, E]) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let current : Ref[SubPull[A, E]?] = { val: None, }
    let emitted : Ref[Bool] = { val: false, }
    latched_pull(() => {
      for ;; {
        let sub = match current.val {
          Some(s) => s
          None => {
            if @async.is_being_cancelled() {
              return Halt(
                @Concurrent.Cause::interrupt(
                  UserRequested("Stream::forever cancelled"),
                ),
              )
            }
            match SubPull::open(self, scope, group) {
              Ok(s) => {
                current.val = Some(s)
                emitted.val = false
                s
              }
              Err(cause) => return Halt(cause)
            }
          }
        }
        match sub.next() {
          Emit(chunk) => {
            emitted.val = true
            return Emit(chunk)
          }
          Halt(cause) => return Halt(cause)
          End => {
            current.val = None
            if !emitted.val {
              // an empty repetition must not starve other tasks
              let yielded = @async.handle_cancellation(() => @async.pause()) catch {
                _ => Some(())
              }
              if yielded is None {
                return Halt(
                  @Concurrent.Cause::interrupt(
                    UserRequested("Stream::forever cancelled"),
                  ),
                )
              }
            }
          }
        }
      }
    })
  })
}

///|
/// Emit every element, then keep re-emitting it for as long as `schedule`
/// (stepped with the element as input) continues, sleeping each delay on
/// `clock`. A fresh schedule run is used per element.
pub fn[A, E, Out] Stream::repeat_elements(
  self : Stream[A, E],
  schedule : @Schedule.StepSchedule[Out, A],
  clock? : @Async.AsyncClock,
) -> Stream[A, E] {
  let clk = clock.unwrap_or(@Async.AsyncClock::live())
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let buf : Ref[Array[A]] = { val: [], }
    let idx : Ref[Int32] = { val: 0, }
    let repeating : Ref[(A, @Schedule.StepDriver[Out, A])?] = { val: None, }
    latched_pull(() => {
      for ;; {
        match repeating.val {
          Some((element, driver)) =>
            match driver.step(clk.now_ms(), element) {
              Continue(_, delay_ms) => {
                if delay_ms > 0L && !clk.sleep_ms(delay_ms) {
                  return Halt(
                    @Concurrent.Cause::interrupt(
                      UserRequested("Stream::repeat_elements cancelled"),
                    ),
                  )
                }
                if @async.is_being_cancelled() {
                  return Halt(
                    @Concurrent.Cause::interrupt(
                      UserRequested("Stream::repeat_elements cancelled"),
                    ),
                  )
                }
                return Emit([element])
              }
              Done(_) => repeating.val = None
            }
          None =>
            if idx.val < buf.val.length() {
              let element = buf.val[idx.val]
              idx.val = idx.val + 1
              repeating.val = Some((element, schedule.to_driver()))
              return Emit([element])
            } else {
              match up.next() {
                Emit(chunk) => {
                  buf.val = chunk
                  idx.val = 0
                }
                End => return End
                Halt(cause) => return Halt(cause)
              }
            }
        }
      }
    })
  })
}

///|
/// Recover from a defect by switching to `recover(defect)`. Typed failures
/// and interruptions are not handled.
pub fn[A, E] Stream::catch_defect(
  self : Stream[A, E],
  recover : (@Concurrent.Defect) -> Stream[A, E],
) -> Stream[A, E] {
  self.catch_cause(cause => {
    match cause.find_die() {
      Some(defect) if !cause.has_interrupt() => recover(defect)
      _ => Stream::fail_cause(cause)
    }
  })
}

///|
/// Recover from typed failures matching `predicate` by switching to
/// `recover(e)`; other failures, defects and interruptions propagate unchanged.
pub fn[A, E] Stream::catch_if(
  self : Stream[A, E],
  predicate : (E) -> Bool,
  recover : (E) -> Stream[A, E],
) -> Stream[A, E] {
  self.catch_some(e => if predicate(e) { Some(recover(e)) } else { None })
}

///|
/// Recover from causes matching `predicate` by switching to `recover(cause)`;
/// any other cause propagates unchanged.
pub fn[A, E] Stream::catch_cause_if(
  self : Stream[A, E],
  predicate : (@Concurrent.Cause[E]) -> Bool,
  recover : (@Concurrent.Cause[E]) -> Stream[A, E],
) -> Stream[A, E] {
  self.catch_cause(cause => {
    if predicate(cause) {
      recover(cause)
    } else {
      Stream::fail_cause(cause)
    }
  })
}

///|
/// Replace a typed failure with a single final element computed by `f`.
pub fn[A, E, E2] Stream::or_else_succeed(
  self : Stream[A, E],
  f : (E) -> A,
) -> Stream[A, E2] {
  self.catch_all(e => Stream::succeed(f(e)))
}

///|
/// Switch to `fallback()` if this stream ends without emitting any element.
pub fn[A, E] Stream::or_else_if_empty(
  self : Stream[A, E],
  fallback : () -> Stream[A, E],
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let primary : SubPull[A, E] = match SubPull::open(self, scope, group) {
      Ok(s) => s
      Err(cause) => return Pull::halt(cause)
    }
    let emitted : Ref[Bool] = { val: false, }
    let alt : Ref[Pull[A, E]?] = { val: None, }
    latched_pull(() => {
      match alt.val {
        Some(p) => return p.next()
        None => ()
      }
      match primary.next() {
        Emit(chunk) => {
          emitted.val = true
          Emit(chunk)
        }
        Halt(cause) => Halt(cause)
        End =>
          if emitted.val {
            End
          } else {
            let p = fallback().to_pull(scope, group)
            alt.val = Some(p)
            p.next()
          }
      }
    })
  })
}

///|
/// Turn typed failures into defects, freeing the error type. `render` formats
/// the failure for the defect message.
pub fn[A, E, E2] Stream::or_die(
  self : Stream[A, E],
  render? : (E) -> String,
) -> Stream[A, E2] {
  self.transform_pull((up, _scope, _group) => {
    Pull::new(() => {
      match up.next() {
        Emit(chunk) => Emit(chunk)
        End => End
        Halt(cause) => {
          let reasons : Array[@Concurrent.Reason[E2]] = []
          for r in cause.reasons {
            match r {
              Fail(e) => {
                let message = match render {
                  Some(g) => g(e)
                  None => "Stream::or_die: typed failure escalated to defect"
                }
                reasons.push(Die({ message, location: "Stream::or_die", }))
              }
              Die(d) => reasons.push(Die(d))
              Interrupt(c) => reasons.push(Interrupt(c))
              Cleanup(cf) => reasons.push(Cleanup(cf))
            }
          }
          Halt({ reasons, })
        }
      }
    })
  })
}

///|
/// End the stream silently when it fails with a typed failure. Defects and
/// interruptions still propagate.
pub fn[A, E, E2] Stream::ignore(self : Stream[A, E]) -> Stream[A, E2] {
  self.catch_all(_e => Stream::empty())
}

///|
/// End the stream silently on typed failures and defects. Interruption is not
/// swallowed (it still halts), unlike Effect's `ignoreCause`, so that
/// cancellation stays observable.
pub fn[A, E, E2] Stream::ignore_cause(self : Stream[A, E]) -> Stream[A, E2] {
  self.catch_cause(cause => {
    if cause.has_interrupt() {
      Stream::fail_cause(recast_non_fail_cause(cause.keep_interrupts_()))
    } else {
      Stream::empty()
    }
  })
}

///|
fn[E] @Concurrent.Cause::keep_interrupts_(
  self : @Concurrent.Cause[E],
) -> @Concurrent.Cause[E] {
  self.filter_reasons(r => r is Interrupt(_))
}

///|
/// Observe the cause of a halting stream with the effectful `f` before it is
/// propagated. If `f` itself does not succeed, its cause replaces the original.
pub fn[A, E] Stream::tap_cause(
  self : Stream[A, E],
  f : async (@Concurrent.Cause[E]) -> @Concurrent.Outcome[Unit, E],
) -> Stream[A, E] {
  self.transform_pull((up, _scope, _group) => {
    latched_pull(() => {
      match up.next() {
        Halt(cause) =>
          if cause.is_interrupted_only() {
            Halt(cause)
          } else {
            match run_guarded("Stream::tap_cause", () => f(cause)) {
              Success(_) => Halt(cause)
              other => Halt(other.to_cause())
            }
          }
        other => other
      }
    })
  })
}

///|
/// Observe the first defect of a halting stream with the effectful `f`.
pub fn[A, E] Stream::tap_defect(
  self : Stream[A, E],
  f : async (@Concurrent.Defect) -> @Concurrent.Outcome[Unit, E],
) -> Stream[A, E] {
  self.tap_cause(cause => {
    match cause.find_die() {
      Some(defect) => f(defect)
      None => @Concurrent.Outcome::Success(())
    }
  })
}

///|
/// Observe both channels: `on_element` runs for every element and `on_error`
/// for a typed failure, before either is passed on.
pub fn[A, E] Stream::tap_both(
  self : Stream[A, E],
  on_element~ : async (A) -> @Concurrent.Outcome[Unit, E],
  on_error~ : async (E) -> @Concurrent.Outcome[Unit, E],
) -> Stream[A, E] {
  self
  .tap_async(on_element)
  .tap_cause(cause => {
    match cause.find_fail() {
      Some(e) => on_error(e)
      None => @Concurrent.Outcome::Success(())
    }
  })
}

///|
/// Run `f` once, just before the first element is pulled from upstream. A
/// failing `f` fails the stream without pulling upstream.
pub fn[A, E] Stream::on_start(
  self : Stream[A, E],
  f : async () -> @Concurrent.Outcome[Unit, E],
) -> Stream[A, E] {
  self.transform_pull((up, _scope, _group) => {
    let started : Ref[Bool] = { val: false, }
    latched_pull(() => {
      if !started.val {
        started.val = true
        match run_guarded("Stream::on_start", f) {
          Success(_) => ()
          other => return Halt(other.to_cause())
        }
      }
      up.next()
    })
  })
}

///|
/// Run `f` with the first element emitted by the stream, before it is passed
/// downstream.
pub fn[A, E] Stream::on_first(
  self : Stream[A, E],
  f : async (A) -> @Concurrent.Outcome[Unit, E],
) -> Stream[A, E] {
  self.transform_pull((up, _scope, _group) => {
    let seen : Ref[Bool] = { val: false, }
    latched_pull(() => {
      for ;; {
        match up.next() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              if !seen.val {
                seen.val = true
                match run_guarded("Stream::on_first", () => f(chunk[0])) {
                  Success(_) => ()
                  other => return Halt(other.to_cause())
                }
              }
              return Emit(chunk)
            }
          other => return other
        }
      }
    })
  })
}

///|
/// Run `f` once after the stream has ended cleanly (not on failure or early
/// exit). A failing `f` fails the stream.
pub fn[A, E] Stream::on_end(
  self : Stream[A, E],
  f : async () -> @Concurrent.Outcome[Unit, E],
) -> Stream[A, E] {
  self.transform_pull((up, _scope, _group) => {
    latched_pull(() => {
      match up.next() {
        End =>
          match run_guarded("Stream::on_end", f) {
            Success(_) => End
            other => Halt(other.to_cause())
          }
        other => other
      }
    })
  })
}

///|
/// Run `cleanup(cause)` when the stream halts with a failure, defect or
/// interruption. The cleanup is protected from cancellation and the original
/// cause is always propagated.
pub fn[A, E] Stream::on_error(
  self : Stream[A, E],
  cleanup : async (@Concurrent.Cause[E]) -> Unit,
) -> Stream[A, E] {
  self.transform_pull((up, _scope, _group) => {
    latched_pull(() => {
      match up.next() {
        Halt(cause) => {
          @async.protect_from_cancel(() => cleanup(cause)) catch {
            _ => ()
          }
          Halt(cause)
        }
        other => other
      }
    })
  })
}

///|
/// Buffer up to `capacity` upstream chunks (not elements) between a background
/// producer and the consumer.
pub fn[A, E] Stream::buffer_array(
  self : Stream[A, E],
  capacity : Int32,
  strategy~ : @State.QueueStrategy = Bounded,
) -> Stream[A, E] {
  self.chunks().buffer(capacity, strategy~).flatten_chunks()
}

///|
/// Repeatedly aggregate elements with `sink` while upstream keeps producing in
/// the background; each completed sink result is emitted.
pub fn[A, B, E] Stream::aggregate(
  self : Stream[A, E],
  sink : Sink[B, A, E],
) -> Stream[B, E] {
  self.aggregate_within(sink, @Concurrent.Duration::Infinity)
}

///|
/// Selectively recover from any halt `@Concurrent.Cause[E]` where `recover(cause)`
/// returns `Some(fallback)`, propagating unmatched causes unchanged.
pub fn[A, E] Stream::catch_cause_filter(
  self : Stream[A, E],
  recover : (@Concurrent.Cause[E]) -> Stream[A, E]?,
) -> Stream[A, E] {
  self.catch_cause(cause => {
    match recover(cause) {
      Some(fallback) => fallback
      None => Stream::fail_cause(cause)
    }
  })
}

///|
/// Emit byte chunks until emitting the next chunk would exceed `max_bytes`,
/// then drop the crossing chunk, finalize upstream, and switch to
/// `on_limit_reached()`.
pub fn[E] Stream::limit_bytes(
  self : Stream[Bytes, E],
  max_bytes : Int64,
  on_limit_reached : () -> Stream[Bytes, E],
) -> Stream[Bytes, E] {
  let limit = if max_bytes < 0L { 0L } else { max_bytes }
  Stream::suspend(() => {
    let seen : Ref[Int64] = { val: 0L, }
    let exceeded : Ref[Bool] = { val: false, }
    self
    .take_while(chunk => {
      let next_size = seen.val + chunk.length().to_int64()
      if next_size > limit {
        exceeded.val = true
        false
      } else {
        seen.val = next_size
        true
      }
    })
    .concat(
      Stream::suspend(() => {
        if exceeded.val {
          on_limit_reached()
        } else {
          Stream::empty()
        }
      }),
    )
  })
}
