/// - **Overlay**: raii-async — Cross-package `Stream` bridges to `State` queues/pubsubs/subscription-refs, `Schedule`, `Async.Task`, `AsyncScope`, and `Observe.Tracer`.

///|
/// Construct a `Stream[A, E]` reading elements from a `@State.Dequeue[A, E]`
/// until `Done`, `Failed(cause)`, or `Interrupted(reason)`.
///
/// Each pull waits for one element and then drains whatever else is already
/// buffered, emitting chunks of up to `max_chunk_size` elements (clamped `>= 1`;
/// Effect `Stream.fromQueue`). A cancelled pull reports an interruption without
/// ending the stream, so the next pull resumes reading the queue.
pub fn[A, E] Stream::from_queue(
  dequeue : @State.Dequeue[A, E],
  max_chunk_size~ : Int32 = 4096,
) -> Stream[A, E] {
  let max_chunk = clamp_positive(max_chunk_size)
  Stream::from_pull((_scope, _group) => {
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      if @async.is_being_cancelled() {
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("Stream::from_queue cancelled"),
          ),
        )
      }
      match dequeue.take() {
        Value(v) =>
          if max_chunk == 1 {
            Emit([v])
          } else {
            let rest = dequeue.take_up_to(max_chunk - 1)
            if rest.is_empty() {
              Emit([v])
            } else {
              let chunk : Array[A] = Array(capacity=rest.length() + 1)
              chunk.push(v)
              chunk.append(rest)
              Emit(chunk)
            }
          }
        Done => {
          done.val = true
          End
        }
        Failed(cause) => {
          done.val = true
          Halt(cause)
        }
        Interrupted(reason) => {
          let cause = @Concurrent.Cause::interrupt(reason)
          if !is_cancelled_pull(cause) {
            done.val = true
          }
          Halt(cause)
        }
      }
    })
  })
}

///|
/// Run this `Stream[A, E]` and push all emitted elements into `@State.Enqueue[A, E]`.
/// When `end_on_complete` is `true` (default), signals `enqueue.end()` on clean
/// completion and `enqueue.fail_cause(cause)` on halt.
#alias(run_into_queue)
pub async fn[A, E] Stream::to_queue(
  self : Stream[A, E],
  enqueue : @State.Enqueue[A, E],
  end_on_complete~ : Bool = true,
) -> @Concurrent.Outcome[Unit, E] noraise {
  self.with_pull(pull => {
    for ;; {
      if @async.is_being_cancelled() {
        let cause : @Concurrent.Cause[E] = @Concurrent.Cause::interrupt(
          UserRequested("Stream::to_queue cancelled"),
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
                  UserRequested("Stream::to_queue offer cancelled"),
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
          // Effect `Stream.runIntoQueue` forwards the failure to the queue and
          // the run itself succeeds with void.
          if end_on_complete {
            ignore(enqueue.fail_cause(cause))
            return @Concurrent.Outcome::Success(())
          }
          return @Concurrent.Outcome::from_cause(cause)
        }
      }
    }
  })
}

///|
/// Subscribe to a `@State.BackpressurePubSub[A]` inside the stream's `@Async.AsyncScope`,
/// automatically unsubscribing when the stream ends, fails, or is cancelled early.
pub fn[A, E] Stream::from_backpressure_pubsub(
  pubsub : @State.BackpressurePubSub[A],
) -> Stream[A, E] {
  Stream::from_pull((scope, _group) => {
    let sub = match pubsub.subscribe_scoped(scope) {
      Ok(s) => s
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      if @async.is_being_cancelled() {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("Stream::from_backpressure_pubsub cancelled"),
          ),
        )
      }
      match sub.take() {
        Some(v) => Emit([v])
        None => {
          done.val = true
          if @async.is_being_cancelled() {
            Halt(
              @Concurrent.Cause::interrupt(
                UserRequested("Stream::from_backpressure_pubsub cancelled"),
              ),
            )
          } else {
            End
          }
        }
      }
    })
  })
}

///|
/// Run this `Stream[A, E]` and publish every emitted element into `@State.BackpressurePubSub[A]`.
#alias(run_into_pubsub)
pub async fn[A, E] Stream::to_pubsub(
  self : Stream[A, E],
  pubsub : @State.BackpressurePubSub[A],
) -> @Concurrent.Outcome[Unit, E] noraise {
  self.with_pull(pull => {
    for ;; {
      if @async.is_being_cancelled() {
        return @Concurrent.Outcome::Interrupted(
          UserRequested("Stream::to_pubsub cancelled"),
        )
      }
      match pull.next() {
        Emit(chunk) =>
          for x in chunk {
            if !pubsub.publish(x) {
              if @async.is_being_cancelled() {
                return @Concurrent.Outcome::Interrupted(
                  UserRequested("Stream::to_pubsub publish cancelled"),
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
/// Run this `Stream[A, E]` and publish every emitted element into `pubsub`.
/// When `shutdown_on_end` is `true`, shuts down `pubsub` when the stream completes
/// or halts (Effect `Stream.runIntoPubSub` parity).
pub async fn[A, E] Stream::run_into_pub_sub(
  self : Stream[A, E],
  pubsub : @State.BackpressurePubSub[A],
  shutdown_on_end~ : Bool = false,
) -> @Concurrent.Outcome[Unit, E] noraise {
  let out = self.to_pubsub(pubsub)
  if shutdown_on_end {
    ignore(pubsub.shutdown())
  }
  out
}

///|
/// Allocate a bounded `@State.BackpressurePubSub[A]` bound to `scope`, fork a
/// background fiber inside `group` pumping `self` into it, and return the pubsub
/// handle (Effect `Stream.toPubSub` parity). When `scope` closes, the producer
/// fiber is interrupted and the pubsub is shut down cleanly.
pub async fn[A, E] Stream::to_pub_sub_scoped(
  self : Stream[A, E],
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
  capacity~ : Int32,
  shutdown_on_end~ : Bool = false,
) -> @Concurrent.Outcome[@State.BackpressurePubSub[A], E] noraise {
  scope
  .acquire_release(
    "Stream::to_pub_sub_scoped",
    () => {
      let pubsub : @State.BackpressurePubSub[A] = @State.BackpressurePubSub::bounded(
        capacity,
      )
      let fiber = @Async.Fiber::fork(group, () => {
        @Concurrent.Exit::from_outcome(
          self.run_into_pub_sub(pubsub, shutdown_on_end~),
        )
      })
      @Concurrent.Outcome::Success((pubsub, fiber))
    },
    (pair, _status) => {
      let (pubsub, fiber) = pair
      ignore(pubsub.shutdown())
      ignore(fiber.interrupt())
      Ok(())
    },
  )
  .map(pair => pair.0)
}

///|
/// Observe a `@Stm.TxSubscriptionRef[A]` as a `Stream[A, E]`: subscribes atomically
/// inside an STM transaction via `sub_ref.changes(tx)`, emits the initial value and
/// every subsequent committed change, and unsubscribes deterministically when the
/// stream's scope closes (Effect `TxSubscriptionRef.changesStream` parity).
pub fn[A, E] Stream::changes_stream(
  sub_ref : @Stm.TxSubscriptionRef[A],
  poll_interval? : @Concurrent.Duration,
  clock? : @Async.AsyncClock,
) -> Stream[A, E] {
  Stream::from_pull((scope, _group) => {
    let sub_opt : Ref[@Stm.TxSubscription[A]?] = { val: None, }
    let mut sub_attempts = 0
    while sub_attempts < 64 {
      match @Stm.run_tx(tx => sub_ref.changes(tx)) {
        Committed(s) => {
          sub_opt.val = Some(s)
          break
        }
        Conflict => sub_attempts = sub_attempts + 1
        _ => break
      }
    }
    let sub = match sub_opt.val {
      Some(s) => s
      None =>
        return Pull::halt(
          @Concurrent.Cause::die({
            message: "Stream::changes_stream failed to subscribe to TxSubscriptionRef",
            location: "Stream::changes_stream",
          }),
        )
    }
    let closed : Ref[Bool] = { val: false, }
    let active_cond : Ref[@cond_var.Cond?] = { val: None, }
    match
      scope.add_finalizer("Stream::changes_stream", fn(_status) {
        closed.val = true
        if active_cond.val is Some(c) {
          c.broadcast()
        }
        let mut tries = 0
        while tries < 64 {
          match @Stm.run_tx(tx => sub.unsubscribe(tx)) {
            Committed(_) => break
            Conflict => tries = tries + 1
            _ => break
          }
        }
        Ok(())
      }) {
      Ok(_) => ()
      Err(msg) => {
        let mut tries = 0
        while tries < 64 {
          match @Stm.run_tx(tx => sub.unsubscribe(tx)) {
            Committed(_) => break
            Conflict => tries = tries + 1
            _ => break
          }
        }
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
      }
    }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      for ;; {
        if done.val || closed.val {
          done.val = true
          return End
        }
        if @async.is_being_cancelled() {
          done.val = true
          return Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("Stream::changes_stream cancelled"),
            ),
          )
        }
        let (status, watch) = @Stm.run_tx_watch(tx => sub.recv(tx))
        match status {
          Committed(Some(v)) => return Emit([v])
          Committed(None) => {
            done.val = true
            return End
          }
          Conflict => {
            let paused = @async.handle_cancellation(() => @async.pause()) catch {
              _ => None
            }
            if paused is None {
              done.val = true
              return Halt(
                @Concurrent.Cause::interrupt(
                  UserRequested("Stream::changes_stream cancelled"),
                ),
              )
            }
          }
          Aborted => {
            done.val = true
            return End
          }
          Retry =>
            if watch.is_empty() {
              match poll_interval {
                Some(dur) => {
                  let clk = clock.unwrap_or(@Async.AsyncClock::live())
                  if !clk.sleep(dur) {
                    done.val = true
                    return Halt(
                      @Concurrent.Cause::interrupt(
                        UserRequested("Stream::changes_stream cancelled"),
                      ),
                    )
                  }
                }
                None => {
                  done.val = true
                  return End
                }
              }
            } else {
              let woken : Ref[Bool] = { val: false, }
              let cond = @cond_var.Cond()
              active_cond.val = Some(cond)
              let unsub_watch = watch.subscribe(() => {
                woken.val = true
                cond.broadcast()
              })
              let wait_ok = {
                defer {
                  unsub_watch()
                  active_cond.val = None
                }
                if woken.val || closed.val {
                  true
                } else {
                  let w = @async.handle_cancellation(() => cond.wait()) catch {
                    _ => None
                  }
                  w is Some(_)
                }
              }
              if !wait_ok {
                done.val = true
                return Halt(
                  @Concurrent.Cause::interrupt(
                    UserRequested("Stream::changes_stream cancelled"),
                  ),
                )
              }
            }
        }
      }
    })
  })
}

///|
/// Run this `Stream[A, E]` and publish every emitted chunk into a
/// `@State.BackpressurePubSub[Take[A, E]]`, publishing `Take::End` on clean
/// completion or `Take::Halt(cause)` on failure/defect/interruption.
pub async fn[A, E] Stream::to_pubsub_take(
  self : Stream[A, E],
  pubsub : @State.BackpressurePubSub[Take[A, E]],
) -> @Concurrent.Outcome[Unit, E] noraise {
  self.with_pull(pull => {
    for ;; {
      if @async.is_being_cancelled() {
        let cause : @Concurrent.Cause[E] = @Concurrent.Cause::interrupt(
          UserRequested("Stream::to_pubsub_take cancelled"),
        )
        ignore(pubsub.publish(Take::Halt(cause)))
        return @Concurrent.Outcome::from_cause(cause)
      }
      match pull.next() {
        Emit(chunk) =>
          if !chunk.is_empty() {
            if !pubsub.publish(Take::Chunk(chunk)) {
              if @async.is_being_cancelled() {
                return @Concurrent.Outcome::Interrupted(
                  UserRequested("Stream::to_pubsub_take publish cancelled"),
                )
              }
              // Rejected by a still-open `Dropping` hub: the chunk is dropped.
              if pubsub.is_open() {
                continue
              }
              return @Concurrent.Outcome::Success(())
            }
          }
        End => {
          ignore(pubsub.publish(Take::End))
          return @Concurrent.Outcome::Success(())
        }
        Halt(cause) => {
          ignore(pubsub.publish(Take::Halt(cause)))
          return @Concurrent.Outcome::from_cause(cause)
        }
      }
    }
  })
}

///|
/// Observe a `@State.SubscriptionRef[A]` as a `Stream[A, E]`: subscribes atomically
/// inside the stream's `@Async.AsyncScope`, emits the current value immediately,
/// and then streams all subsequent updates.
pub fn[A, E] Stream::from_subscription_ref(
  sref : @State.SubscriptionRef[A],
) -> Stream[A, E] {
  Stream::from_pull((scope, _group) => {
    let sub = match sref.subscribe_scoped(scope) {
      Ok(s) => s
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      if @async.is_being_cancelled() {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("Stream::from_subscription_ref cancelled"),
          ),
        )
      }
      match sub.take() {
        Some(v) => Emit([v])
        None => {
          done.val = true
          if @async.is_being_cancelled() {
            Halt(
              @Concurrent.Cause::interrupt(
                UserRequested("Stream::from_subscription_ref cancelled"),
              ),
            )
          } else {
            End
          }
        }
      }
    })
  })
}

///|
/// Construct a `Stream[A, E]` driven by a `@Schedule.StepSchedule[A, Unit]`,
/// sleeping each scheduled delay via `clock` (defaults to live clock) and emitting
/// each schedule output until the schedule returns `Done`.
pub fn[A, E] Stream::from_schedule(
  schedule : @Schedule.StepSchedule[A, Unit],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    let driver = schedule.to_driver()
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      if @async.is_being_cancelled() {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("Stream::from_schedule cancelled"),
          ),
        )
      }
      match driver.step(clock.now_ms(), ()) {
        Continue(out, delay_ms) => {
          if delay_ms > 0L {
            if !clock.sleep_ms(delay_ms) || @async.is_being_cancelled() {
              done.val = true
              return Halt(
                @Concurrent.Cause::interrupt(
                  UserRequested("Stream::from_schedule sleep cancelled"),
                ),
              )
            }
          }
          Emit([out])
        }
        Done(_) => {
          done.val = true
          End
        }
      }
    })
  })
}

///|
/// Construct a single-element `Stream[A, E]` that evaluates async `effect` lazily
/// upon first pull, emitting its `Success(a)` value or halting with its lossless cause.
pub fn[A, E] Stream::from_async(
  effect : async () -> @Concurrent.Outcome[A, E],
) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      done.val = true
      if @async.is_being_cancelled() {
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("Stream::from_async cancelled"),
          ),
        )
      }
      let out : @Concurrent.Outcome[A, E] = match
        (@async.handle_cancellation(() => effect()) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "Stream::from_async raised: \{@debug.to_string(err)}",
                location: "Stream::from_async",
              }),
            )
        }) {
        Some(o) => o
        None =>
          @Concurrent.Outcome::Interrupted(
            UserRequested("Stream::from_async cancelled"),
          )
      }
      match out {
        Success(a) => Emit([a])
        other => Halt(other.to_cause())
      }
    })
  })
}

///|
/// Construct a single-element `Stream[A, E]` that runs an `@Async.Task[A, E]` lazily
/// on first pull, preserving its full `@Concurrent.Cause[E]` on failure.
pub fn[A, E] Stream::from_task(task : @Async.Task[A, E]) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      done.val = true
      if @async.is_being_cancelled() {
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("Stream::from_task cancelled"),
          ),
        )
      }
      match task.run() {
        ExitSuccess(a) => Emit([a])
        ExitFailure(cause) => Halt(cause)
      }
    })
  })
}

///|
/// Construct a `Stream[A, E]` by evaluating async `effect` to produce an inner
/// `Stream[A, E]` when opened, then streaming all of its elements.
pub fn[A, E] Stream::unwrap(
  effect : async () -> @Concurrent.Outcome[Stream[A, E], E],
) -> Stream[A, E] {
  Stream::unwrap_scoped(_scope => effect())
}

///|
/// Construct a `Stream[A, E]` by evaluating scoped async `effect(scope)` to produce
/// an inner `Stream[A, E]` bound to the stream's `@Async.AsyncScope`.
pub fn[A, E] Stream::unwrap_scoped(
  effect : async (@Async.AsyncScope) -> @Concurrent.Outcome[Stream[A, E], E],
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    if @async.is_being_cancelled() {
      return Pull::halt(
        @Concurrent.Cause::interrupt(
          UserRequested("Stream::unwrap_scoped cancelled"),
        ),
      )
    }
    let out : @Concurrent.Outcome[Stream[A, E], E] = match
      (@async.handle_cancellation(() => effect(scope)) catch {
        err =>
          Some(
            @Concurrent.Outcome::Defect({
              message: "Stream::unwrap_scoped raised: \{@debug.to_string(err)}",
              location: "Stream::unwrap_scoped",
            }),
          )
      }) {
      Some(o) => o
      None =>
        @Concurrent.Outcome::Interrupted(
          UserRequested("Stream::unwrap_scoped cancelled"),
        )
    }
    match out {
      Success(inner) => inner.to_pull(scope, group)
      other => Pull::halt(other.to_cause())
    }
  })
}

///|
/// Trace the full lifetime of this `Stream[A, E]` with an `@Observe.Span` started
/// when the stream opens and ended with the exact `@Concurrent.ExitStatus` when
/// the stream's `@Async.AsyncScope` closes.
pub fn[A, E] Stream::with_span(
  self : Stream[A, E],
  tracer : @Observe.Tracer,
  name : String,
  kind~ : @Observe.SpanKind = Internal,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> Stream[A, E] {
  let attrs = attributes.to_owned()
  Stream::from_pull((scope, group) => {
    let span = tracer.start_span(name, attributes=attrs[:], kind~)
    ignore(
      scope.add_finalizer_or_run("Stream::with_span", exit_status => {
        span.end(status=exit_status)
        Ok(())
      }),
    )
    self.to_pull(scope, group)
  })
}

///|
/// Lift a source `Channel[A, Unit, E, Unit, Unit, Unit]` into a `Stream[A, E]`.
pub fn[A, E] Stream::from_channel(
  channel : Channel[A, Unit, E, Unit, Unit, Unit],
) -> Stream[A, E] {
  channel.to_stream()
}

///|
/// Convert this `Stream[A, E]` into a source `Channel[A, Unit, E, Unit, Unit, Unit]`.
pub fn[A, E] Stream::to_channel(
  self : Stream[A, E],
) -> Channel[A, Unit, E, Unit, Unit, Unit] {
  Channel::from_stream(self)
}

///|
/// Pipe elements of `self` through a transforming `Channel[B, A, E, E, Unit, Unit]`,
/// returning the resulting downstream `Stream[B, E]`.
#alias(pipe_through_channel_or_fail)
pub fn[A, B, E] Stream::pipe_through_channel(
  self : Stream[A, E],
  channel : Channel[B, A, E, E, Unit, Unit],
) -> Stream[B, E] {
  Channel::from_stream(self).pipe_to_or_fail(channel).to_stream()
}

///|
/// Pipe elements of `self` repeatedly through `sink`, emitting each output produced by `sink`.
pub fn[A, B, E] Stream::pipe_through(
  self : Stream[A, E],
  sink : Sink[B, A, E],
) -> Stream[B, E] {
  self.transduce(sink)
}
