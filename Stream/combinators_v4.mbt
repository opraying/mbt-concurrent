/// - **Overlay**: raii-async — Effect v4 `Stream::callback`, pagination, sliding windows, deduplication, partitioning, and time-bounded stream combinators.

///|
/// Buffering backpressure strategy for `Stream::callback`.
#derive(Eq, @debug.Debug)
pub(all) enum CallbackStrategy {
  Backpressure
  Dropping
  Sliding
  Unbounded
}

///|
pub impl Show for CallbackStrategy with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend CallbackStrategy with Show::{output, to_string}

///|
/// Push-style emitter passed to `Stream::callback` producers.
pub struct StreamEmitter[A, E] {
  priv queue : @State.Queue[Array[A], E]
  priv cancelled : Ref[Bool]
}

///|
/// Emit a single element `value`, honoring the stream's backpressure strategy.
/// Returns `false` if the stream has ended, failed, or been cancelled, and, with the
/// `Dropping` strategy, when `value` was dropped because the buffer is full
/// (`is_cancelled()` tells the two cases apart).
pub async fn[A, E] StreamEmitter::emit(
  self : StreamEmitter[A, E],
  value : A,
) -> Bool noraise {
  if self.cancelled.val || self.queue.is_done() || self.queue.is_shutdown() {
    return false
  }
  self.queue.offer([value])
}

///|
/// Emit a chunk of elements, honoring the stream's backpressure strategy.
/// Returns `false` like `emit` (stream closed or cancelled, or chunk dropped by the
/// `Dropping` strategy).
pub async fn[A, E] StreamEmitter::emit_chunk(
  self : StreamEmitter[A, E],
  chunk : ArrayView[A],
) -> Bool noraise {
  if self.cancelled.val || self.queue.is_done() || self.queue.is_shutdown() {
    return false
  }
  if chunk.is_empty() {
    return true
  }
  let arr : Array[A] = Array(capacity=chunk.length())
  for x in chunk {
    arr.push(x)
  }
  self.queue.offer(arr)
}

///|
/// Complete the stream cleanly after all buffered items are drained.
pub fn[A, E] StreamEmitter::end(self : StreamEmitter[A, E]) -> Unit {
  ignore(self.queue.end())
}

///|
/// Fail the stream with typed domain error `err`.
pub fn[A, E] StreamEmitter::fail(self : StreamEmitter[A, E], err : E) -> Unit {
  ignore(self.queue.fail(err))
}

///|
/// Fail the stream with lossless `@Concurrent.Cause[E]`.
pub fn[A, E] StreamEmitter::fail_cause(
  self : StreamEmitter[A, E],
  cause : @Concurrent.Cause[E],
) -> Unit {
  ignore(self.queue.fail_cause(cause))
}

///|
/// Return `true` if the downstream consumer has closed or cancelled the stream.
pub fn[A, E] StreamEmitter::is_cancelled(self : StreamEmitter[A, E]) -> Bool {
  self.cancelled.val || self.queue.is_shutdown()
}

///|
/// Bridge a push-based async producer callback into a pull-based, backpressured `Stream[A, E]`.
/// When the downstream consumer terminates early (e.g. `take(n)`), the producer fiber is
/// automatically cancelled and the emitter queue is shut down by the enclosing `AsyncScope`.
pub fn[A, E] Stream::callback(
  producer : async (StreamEmitter[A, E]) -> Unit,
  buffer_size~ : Int32 = 64,
  strategy~ : CallbackStrategy = Backpressure,
) -> Stream[A, E] {
  let cap = clamp_positive(buffer_size)
  Stream::from_pull((scope, group) => {
    let queue : @State.Queue[Array[A], E] = match strategy {
      Backpressure => @State.Queue::bounded(cap)
      Dropping => @State.Queue::dropping(cap)
      Sliding => @State.Queue::sliding(cap)
      Unbounded => @State.Queue::unbounded()
    }
    let cancelled : Ref[Bool] = { val: false, }
    let emitter : StreamEmitter[A, E] = { queue, cancelled, }
    let task = group.spawn(allow_failure=true, () => {
      let res = @async.handle_cancellation(() => producer(emitter)) catch {
        err => {
          ignore(
            queue.fail_cause(
              @Concurrent.Cause::die({
                message: "Stream::callback producer raised: \{@debug.to_string(err)}",
                location: "Stream::callback",
              }),
            ),
          )
          Some(())
        }
      }
      if res is None {
        cancelled.val = true
        ignore(queue.shutdown())
      } else {
        ignore(queue.end())
      }
    })
    ignore(
      scope.add_finalizer_or_run("Stream::callback", _exit => {
        cancelled.val = true
        ignore(queue.shutdown())
        task.cancel()
        Ok(())
      }),
    )
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      match queue.take() {
        Value(chunk) => Emit(chunk)
        Done => {
          done.val = true
          End
        }
        Failed(cause) => {
          done.val = true
          Halt(cause)
        }
        Interrupted(reason) => {
          done.val = true
          Halt(@Concurrent.Cause::interrupt(reason))
        }
      }
    })
  })
}

///|
/// Unfold paginated chunks synchronously starting from `initial` state until `step(state)` returns `None`.
pub fn[S, A, E] Stream::paginate(
  initial : S,
  step : (S) -> (Array[A], S?),
) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    let next_state : Ref[S?] = { val: Some(initial), }
    Pull::new(() => {
      for ;; {
        match next_state.val {
          None => return End
          Some(s) => {
            let (chunk, next) = step(s)
            next_state.val = next
            if !chunk.is_empty() {
              return Emit(chunk)
            }
          }
        }
      }
    })
  })
}

///|
/// Unfold paginated chunks asynchronously starting from `initial` state until `step(state)` yields `None`.
pub fn[S, A, E] Stream::paginate_async(
  initial : S,
  step : async (S) -> @Concurrent.Outcome[(Array[A], S?), E],
) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    let next_state : Ref[S?] = { val: Some(initial), }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match next_state.val {
          None => {
            done.val = true
            return End
          }
          Some(s) => {
            let out = match
              (@async.handle_cancellation(() => step(s)) catch {
                err =>
                  Some(
                    @Concurrent.Outcome::Defect({
                      message: "Stream::paginate_async raised: \{@debug.to_string(err)}",
                      location: "Stream::paginate_async",
                    }),
                  )
              }) {
              Some(o) => o
              None =>
                @Concurrent.Outcome::Interrupted(
                  UserRequested("Stream::paginate_async cancelled"),
                )
            }
            match out {
              Success((chunk, next)) => {
                next_state.val = next
                if !chunk.is_empty() {
                  return Emit(chunk)
                }
              }
              other => {
                done.val = true
                match @Concurrent.Exit::from_outcome(other) {
                  ExitFailure(cause) => return Halt(cause)
                  ExitSuccess(_) => return End
                }
              }
            }
          }
        }
      }
    })
  })
}

///|
/// Repeat this stream according to `schedule`: after each clean end the schedule
/// is stepped, its delay is slept on `clock`, and the stream is opened again.
/// Every repetition runs in its own forked scope that is closed (finalizers run)
/// before the next repetition starts. Failures are not retried.
#alias(repeat)
pub fn[A, E, Out] Stream::repeat_schedule(
  self : Stream[A, E],
  schedule : @Schedule.StepSchedule[Out, Unit],
  clock? : @Async.AsyncClock,
) -> Stream[A, E] {
  let clk = clock.unwrap_or(@Async.AsyncClock::live())
  Stream::from_pull((scope, group) => {
    let driver = schedule.to_driver()
    let current : Ref[SubPull[A, E]?] = { val: None, }
    latched_pull(() => {
      for ;; {
        let sub = match current.val {
          Some(s) => s
          None =>
            match SubPull::open(self, scope, group) {
              Ok(s) => {
                current.val = Some(s)
                s
              }
              Err(cause) => return Halt(cause)
            }
        }
        match sub.next() {
          Emit(chunk) => return Emit(chunk)
          Halt(cause) => return Halt(cause)
          End => {
            current.val = None
            match driver.step(clk.now_ms(), ()).delay_ms() {
              None => return End
              Some(delay_ms) =>
                if delay_ms > 0L && !clk.sleep_ms(delay_ms) {
                  return Halt(
                    @Concurrent.Cause::interrupt(
                      UserRequested("Stream::repeat_schedule cancelled"),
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
/// Infinitely evaluate `effect` and emit each resulting element until failure or cancellation.
#alias(from_async_repeat)
pub fn[A, E] Stream::repeat_effect(
  effect : async () -> @Concurrent.Outcome[A, E],
) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      let out = match
        (@async.handle_cancellation(() => effect()) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "Stream::repeat_effect raised: \{@debug.to_string(err)}",
                location: "Stream::repeat_effect",
              }),
            )
        }) {
        Some(o) => o
        None =>
          @Concurrent.Outcome::Interrupted(
            UserRequested("Stream::repeat_effect cancelled"),
          )
      }
      match out {
        Success(v) => Emit([v])
        other => {
          done.val = true
          match @Concurrent.Exit::from_outcome(other) {
            ExitFailure(cause) => Halt(cause)
            ExitSuccess(_) => End
          }
        }
      }
    })
  })
}

///|
/// Emit overlapping sliding windows of `window_size` elements advancing by `step` elements each time.
/// When the upstream ends (or fails) with buffered elements that have not been part of
/// an emitted window yet, a final partial window is emitted before the end (or failure),
/// as Effect's `Stream.sliding` / `Stream.slidingSize`.
#alias(sliding_size)
pub fn[A, E] Stream::sliding(
  self : Stream[A, E],
  window_size : Int32,
  step~ : Int32 = 1,
) -> Stream[Array[A], E] {
  let win = clamp_positive(window_size)
  let stride = clamp_positive(step)
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let buf : @deque.Deque[A] = @deque.Deque([])
    let mut skip_remaining = 0
    let mut emitted = false
    let pending_halt : Ref[@Concurrent.Cause[E]?] = { val: None, }
    let done : Ref[Bool] = { val: false, }
    // Final partial window: everything still buffered unless it is exactly the
    // overlap of the last emitted window (no element arrived since).
    let flush_partial = () => {
      if buf.is_empty() || (emitted && buf.length() <= win - stride) {
        None
      } else {
        let frame : Array[A] = Array(capacity=buf.length())
        for x in buf {
          frame.push(x)
        }
        buf.clear()
        Some(frame)
      }
    }
    Pull::new(() => {
      if pending_halt.val is Some(c) {
        pending_halt.val = None
        return Halt(c)
      }
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let out : Array[Array[A]] = []
            for x in chunk {
              if skip_remaining > 0 {
                skip_remaining = skip_remaining - 1
                continue
              }
              buf.push_back(x)
              if buf.length() == win {
                let frame : Array[A] = Array(capacity=win)
                for i in 0..<win {
                  frame.push(buf[i])
                }
                out.push(frame)
                emitted = true
                if stride >= win {
                  buf.clear()
                  skip_remaining = stride - win
                } else {
                  for _ in 0..<stride {
                    ignore(buf.pop_front())
                  }
                }
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          End => {
            done.val = true
            match flush_partial() {
              Some(frame) => return Emit([frame])
              None => return End
            }
          }
          Halt(c) => {
            done.val = true
            match flush_partial() {
              Some(frame) => {
                pending_halt.val = Some(c)
                return Emit([frame])
              }
              None => return Halt(c)
            }
          }
        }
      }
    })
  })
}

///|
/// Emit only globally distinct elements (first occurrence wins), tracking seen keys in a hash map.
pub fn[A : Eq + Hash, E] Stream::dedupe(self : Stream[A, E]) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let seen : Map[A, Unit] = Map([])
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let out : Array[A] = []
            for x in chunk {
              if !seen.contains(x) {
                seen[x] = ()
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
  })
}

///|
/// Suppress consecutive elements whose projected key `key(x)` equals the previous element's key.
pub fn[A, K : Eq, E] Stream::changes_by(
  self : Stream[A, E],
  key : (A) -> K,
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let prev : Ref[K?] = { val: None, }
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let out : Array[A] = []
            for x in chunk {
              let k = key(x)
              match prev.val {
                Some(pk) if pk == k => ()
                _ => {
                  prev.val = Some(k)
                  out.push(x)
                }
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
  })
}

///|
/// Partition `self` into two scoped streams `(left, right)` routed by `classify`:
/// `Ok(b)` routes to the left stream and `Err(c)` routes to the right stream.
/// The shared upstream pump is bound to `scope` and `group` so closing `scope` cleans up both branches.
pub fn[A, B, C, E] Stream::partition_either(
  self : Stream[A, E],
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
  classify : async (A) -> @Concurrent.Outcome[Result[B, C], E],
  buffer_size~ : Int32 = 32,
) -> (Stream[B, E], Stream[C, E]) {
  let cap = clamp_positive(buffer_size)
  let left_q : @State.Queue[B, E] = @State.Queue::bounded(cap)
  let right_q : @State.Queue[C, E] = @State.Queue::bounded(cap)
  let pump = group.spawn(allow_failure=true, () => {
    let pull = self.to_pull(scope, group)
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for x in chunk {
            let res = match
              (@async.handle_cancellation(() => classify(x)) catch {
                err =>
                  Some(
                    @Concurrent.Outcome::Defect({
                      message: "Stream::partition_either raised: \{@debug.to_string(err)}",
                      location: "Stream::partition_either",
                    }),
                  )
              }) {
              Some(o) => o
              None =>
                @Concurrent.Outcome::Interrupted(
                  UserRequested("Stream::partition_either cancelled"),
                )
            }
            match res {
              Success(Ok(b)) => ignore(left_q.offer(b))
              Success(Err(c)) => ignore(right_q.offer(c))
              other => {
                match @Concurrent.Exit::from_outcome(other) {
                  ExitFailure(cause) => {
                    ignore(left_q.fail_cause(cause))
                    ignore(right_q.fail_cause(cause))
                  }
                  ExitSuccess(_) => {
                    ignore(left_q.end())
                    ignore(right_q.end())
                  }
                }
                return
              }
            }
          }
        End => {
          ignore(left_q.end())
          ignore(right_q.end())
          return
        }
        Halt(cause) => {
          ignore(left_q.fail_cause(cause))
          ignore(right_q.fail_cause(cause))
          return
        }
      }
    }
  })
  ignore(
    scope.add_finalizer("Stream::partition_either", _exit => {
      ignore(left_q.shutdown())
      ignore(right_q.shutdown())
      pump.cancel()
      Ok(())
    }),
  )
  (
    Stream::from_queue(left_q.as_dequeue()),
    Stream::from_queue(right_q.as_dequeue()),
  )
}

///|
/// Cleanly end `self` once `duration` elapses (after the current in-flight pull finishes, if any).
pub fn[A, E, D : @Concurrent.ToDuration] Stream::halt_after(
  self : Stream[A, E],
  duration : D,
  clock? : @Async.AsyncClock,
) -> Stream[A, E] {
  let clk = clock.unwrap_or(@Async.AsyncClock::live())
  let ms = match duration.to_duration().to_millis() {
    Some(v) => if v < 0L { 0L } else { v }
    None => return self
  }
  Stream::from_pull((scope, group) => {
    let signal : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
    let timer = group.spawn(allow_failure=true, () => {
      if clk.sleep_ms(ms) {
        ignore(signal.succeed(()))
      }
    })
    ignore(
      scope.add_finalizer_or_run("Stream::halt_after", _exit => {
        timer.cancel()
        Ok(())
      }),
    )
    self.halt_when(signal).to_pull(scope, group)
  })
}

///|
/// Preemptively interrupt and end `self` as soon as `duration` elapses, even mid-pull.
pub fn[A, E, D : @Concurrent.ToDuration] Stream::interrupt_after(
  self : Stream[A, E],
  duration : D,
  clock? : @Async.AsyncClock,
) -> Stream[A, E] {
  let clk = clock.unwrap_or(@Async.AsyncClock::live())
  let ms = match duration.to_duration().to_millis() {
    Some(v) => if v < 0L { 0L } else { v }
    None => return self
  }
  Stream::from_pull((scope, group) => {
    let signal : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
    let timer = group.spawn(allow_failure=true, () => {
      if clk.sleep_ms(ms) {
        ignore(signal.succeed(()))
      }
    })
    ignore(
      scope.add_finalizer_or_run("Stream::interrupt_after", _exit => {
        timer.cancel()
        Ok(())
      }),
    )
    self.interrupt_when(signal).to_pull(scope, group)
  })
}
