/// - **Overlay**: raii-async — Effect v4 parity `Channel` constructors, transform interop, mapping, filtering, stateful folds, and sequencing combinators.

///|
/// Construct a `Channel` from a scoped pull transformation receiving upstream
/// `ChannelInput`, parent `AsyncScope`, and `TaskGroup`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::from_transform(
  transform : async (
    ChannelInput[InElem, InErr, InDone],
    @Async.AsyncScope,
    @async.TaskGroup,
  ) -> @Concurrent.Outcome[
    async () -> ChannelStep[OutElem, OutErr, OutDone] noraise,
    OutErr,
  ],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    match
      run_guarded("Channel::from_transform", () => {
        transform(input, scope, group)
      }) {
      Success(pull_fn) => pull_fn
      other => {
        let cause = other.to_cause()
        () => Halt(cause)
      }
    }
  })
}

///|
/// Construct a `Channel` from a bracketed pull transformation that receives
/// both the parent `AsyncScope` and a forked child `AsyncScope` which is closed
/// deterministically as soon as the transform fails or the resulting pull
/// completes (`Done`) or halts (`Halt`).
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::from_transform_bracket(
  transform : async (
    ChannelInput[InElem, InErr, InDone],
    @Async.AsyncScope,
    @Async.AsyncScope,
    @async.TaskGroup,
  ) -> @Concurrent.Outcome[
    async () -> ChannelStep[OutElem, OutErr, OutDone] noraise,
    OutErr,
  ],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let forked = match scope.fork() {
      Ok(s) => s
      Err(msg) => {
        let cause : @Concurrent.Cause[OutErr] = @Concurrent.Cause::interrupt(
          UserRequested(msg),
        )
        return () => Halt(cause)
      }
    }
    match
      run_guarded("Channel::from_transform_bracket", () => {
        transform(input, scope, forked, group)
      }) {
      Success(pull_fn) => {
        let closed : Ref[Bool] = { val: false, }
        let close_forked = async fn(
          exit : @Concurrent.ExitStatus,
        ) -> Unit noraise {
          if !closed.val {
            closed.val = true
            @async.protect_from_cancel(() => {
              ignore(forked.close_sequential(exit, 5000))
            }) catch {
              _ => ()
            }
          }
        }
        async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
          let step = pull_fn()
          match step {
            Emit(_) => step
            Done(_) => {
              close_forked(Succeeded)
              step
            }
            Halt(cause) => {
              close_forked(cause_to_exit_status(cause))
              step
            }
          }
        }
      }
      other => {
        @async.protect_from_cancel(() => {
          ignore(forked.close_sequential(other.exit_status(), 5000))
        }) catch {
          _ => ()
        }
        let cause = other.to_cause()
        () => Halt(cause)
      }
    }
  })
}

///|
/// Extract the underlying scoped pull transformation function from `self`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::to_transform(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
) -> async (
  ChannelInput[InElem, InErr, InDone],
  @Async.AsyncScope,
  @async.TaskGroup,
) -> (async () -> ChannelStep[OutElem, OutErr, OutDone] noraise) noraise {
  (input, scope, group) => self.to_pull(scope, group, input)
}

///|
/// Transform the opened pull closure of `self` using `f`.
pub fn[
  OutElem,
  OutElem2,
  InElem,
  OutErr,
  OutErr2,
  InErr,
  OutDone,
  OutDone2,
  InDone,
] Channel::transform_pull(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : async (
    async () -> ChannelStep[OutElem, OutErr, OutDone] noraise,
    @Async.AsyncScope,
    @async.TaskGroup,
  ) -> @Concurrent.Outcome[
    async () -> ChannelStep[OutElem2, OutErr2, OutDone2] noraise,
    OutErr2,
  ],
) -> Channel[OutElem2, InElem, OutErr2, InErr, OutDone2, InDone] {
  Channel::from_transform((input, scope, group) => {
    let up = self.to_pull(scope, group, input)
    f(up, scope, group)
  })
}

///|
/// Construct the identity `Channel` that forwards all upstream chunks, errors,
/// and terminal `Done` values unchanged.
pub fn[Elem, Err, Done] Channel::identity() -> Channel[
  Elem,
  Elem,
  Err,
  Err,
  Done,
  Done,
] {
  Channel::from_pull((_scope, _group, input) => () => input.next())
}

///|
/// Open a closed-input `Channel` inside `scope` and `group` with an empty `Unit`
/// input, returning its `noraise` pull closure.
pub async fn[OutElem, OutErr, OutDone] Channel::to_pull_scoped(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
) -> (async () -> ChannelStep[OutElem, OutErr, OutDone] noraise) noraise {
  self.to_pull(scope, group, ChannelInput::empty(()))
}

///|
/// Fork an async input handler against the upstream `ChannelInput` in the
/// channel's scope while running `self` with an empty `Unit` input.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::embed_input(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  handler : async (ChannelInput[InElem, InErr, InDone]) -> Unit,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let task = group.spawn(allow_failure=true, () => {
      ignore(
        @async.handle_cancellation(() => handler(input)) catch {
          _ => None
        },
      )
    })
    ignore(
      scope.add_finalizer_or_run("Channel::embed_input", _exit => {
        task.cancel()
        join_quietly(task)
        Ok(())
      }),
    )
    self.to_pull(scope, group, ChannelInput::empty(()))
  })
}

///|
/// Construct a `Channel` that emits nothing and immediately finishes with `Done(done)`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::end(
  done : OutDone,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::succeed(done)
}

///|
/// Construct a `Channel` that emits nothing and lazily evaluates `f()` to
/// produce its terminal `Done` value on each open.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::end_sync(
  f : () -> OutDone,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::suspend(() => Channel::succeed(f()))
}

///|
/// Construct a `Channel` that lazily computes `f()` on open, emits it as a
/// single element, and then completes with `Done(())`.
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::sync(
  f : () -> OutElem,
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  Channel::suspend(() => Channel::write(f()))
}

///|
/// Construct a `Channel` that never emits or completes until cancelled.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::never() -> Channel[
  OutElem,
  InElem,
  OutErr,
  InErr,
  OutDone,
  InDone,
] {
  Channel::from_pull((_scope, _group, _input) => {
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
      ignore(gate.wait())
      Halt(
        @Concurrent.Cause::interrupt(UserRequested("Channel::never cancelled")),
      )
    }
  })
}

///|
/// Construct a `Channel` that lazily computes `f()` and halts with that typed failure.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::fail_sync(
  f : () -> OutErr,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::suspend(() => Channel::fail(f()))
}

///|
/// Construct a `Channel` that lazily computes `f()` and halts with that lossless cause.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::fail_cause_sync(
  f : () -> @Concurrent.Cause[OutErr],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::suspend(() => Channel::fail_cause(f()))
}

///|
/// Construct a `Channel` that immediately halts with a defect carrying `message`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::die(
  message : String,
  location~ : String = "Channel::die",
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::fail_cause(@Concurrent.Cause::die({ message, location, }))
}

///|
/// Acquire a scoped resource via `acquire`, register `release(r, exit)` on the
/// channel's `AsyncScope`, emit the acquired resource as a single element, and
/// complete with `Done(())`.
pub fn[R, InElem, OutErr, InErr, InDone] Channel::acquire_release(
  acquire : async () -> @Concurrent.Outcome[R, OutErr],
  release : async (R, @Concurrent.ExitStatus) -> Result[Unit, String],
  resource~ : String = "Channel::acquire_release",
) -> Channel[R, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_pull((scope, _group, _input) => {
    match run_guarded("Channel::acquire_release", acquire) {
      Success(r) => {
        ignore(scope.add_finalizer_or_run(resource, exit => release(r, exit)))
        let emitted : Ref[Bool] = { val: false, }
        () => {
          if emitted.val {
            Done(())
          } else {
            emitted.val = true
            Emit([r])
          }
        }
      }
      other => {
        let cause = other.to_cause()
        () => Halt(cause)
      }
    }
  })
}

///|
/// Construct a `Channel` emitting the elements of `items` in chunks of at most
/// `chunk_size` elements, then completing with `Done(())`.
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::from_array(
  items : ArrayView[OutElem],
  chunk_size~ : Int32 = 64,
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  let snapshot = items.to_owned()
  let step = clamp_positive(chunk_size)
  Channel::from_pull((_scope, _group, _input) => {
    let idx : Ref[Int32] = { val: 0, }
    () => {
      if idx.val >= snapshot.length() {
        return Done(())
      }
      let end_idx = if idx.val + step < snapshot.length() {
        idx.val + step
      } else {
        snapshot.length()
      }
      let chunk : Array[OutElem] = Array(capacity=end_idx - idx.val)
      for i in idx.val..<end_idx {
        chunk.push(snapshot[i])
      }
      idx.val = end_idx
      Emit(chunk)
    }
  })
}

///|
/// Construct a `Channel` emitting all elements from an immutable `@Data.Chunk[OutElem]`.
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::from_chunk(
  chunk : @Data.Chunk[OutElem],
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_array(chunk.to_array()[:])
}

///|
/// Shared multi-pass driver: every open calls `make()` for a fresh iterator
/// and drains it in batches of at most `step` elements.
fn[A, B, InElem, OutErr, InErr, InDone] iterable_channel(
  make : () -> Iter[A],
  step : Int32,
  wrap : (Array[A]) -> Array[B],
) -> Channel[B, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_pull((_scope, _group, _input) => {
    let iter = make()
    let exhausted : Ref[Bool] = { val: false, }
    () => {
      if exhausted.val {
        return Done(())
      }
      let batch : Array[A] = Array(capacity=step)
      for _ in 0..<step {
        match iter.next() {
          Some(v) => batch.push(v)
          None => {
            exhausted.val = true
            break
          }
        }
      }
      if batch.is_empty() {
        Done(())
      } else {
        Emit(wrap(batch))
      }
    }
  })
}

///|
/// Construct a re-runnable `Channel` from an iterator factory (Effect
/// `Channel.fromIterable`): every run (`repeat`, `retry`, a second
/// `run_collect`, ...) calls `make()` for a fresh `Iter[OutElem]` and emits
/// its elements lazily in batches of at most `chunk_size`.
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::from_iterable(
  make : () -> Iter[OutElem],
  chunk_size~ : Int32 = 64,
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  iterable_channel(make, clamp_positive(chunk_size), batch => batch)
}

///|
/// Construct a re-runnable `Channel` emitting batched `Array[A]` chunks
/// (Effect `Channel.fromIterableArray`): every run calls `make()` for a fresh
/// iterator and emits arrays of up to `chunk_size` elements.
pub fn[A, InElem, OutErr, InErr, InDone] Channel::from_iterable_array(
  make : () -> Iter[A],
  chunk_size~ : Int32 = 64,
) -> Channel[Array[A], InElem, OutErr, InErr, Unit, InDone] {
  iterable_channel(make, clamp_positive(chunk_size), batch => [batch])
}

///|
/// Construct a `Channel` from a single-pass `Iter[OutElem]`, emitting batches
/// of at most `chunk_size` elements.
///
/// Same replay semantics as `Stream::from_iter`: the first `replay_limit`
/// elements are cached so later runs see them again; past that bound a second
/// run halts with a defect instead of silently seeing nothing. Prefer
/// `Channel::from_iterable(() => ...)` for channels that are run more than once.
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::from_iter(
  iter : Iter[OutElem],
  chunk_size~ : Int32 = 64,
  replay_limit~ : Int32 = 4096,
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_stream(Stream::from_iter(iter, chunk_size~, replay_limit~))
}

///|
/// Construct a `Channel` by invoking `make_iter()` on each open and emitting
/// its elements lazily (Effect `Channel.fromIterator`; same as
/// `Channel::from_iterable`).
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::from_iterator(
  make_iter : () -> Iter[OutElem],
  chunk_size~ : Int32 = 64,
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_iterable(make_iter, chunk_size~)
}

///|
/// Construct a `Channel` by invoking `make_iter()` on each open and emitting
/// batched `Array[A]` chunks of up to `chunk_size` elements (Effect
/// `Channel.fromIteratorArray`; same as `Channel::from_iterable_array`).
pub fn[A, InElem, OutErr, InErr, InDone] Channel::from_iterator_array(
  make_iter : () -> Iter[A],
  chunk_size~ : Int32 = 64,
) -> Channel[Array[A], InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_iterable_array(make_iter, chunk_size~)
}

///|
/// Evaluate async `effect` when pulled, emit its success value as a single
/// element, and complete with `Done(())`.
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::from_async(
  effect : async () -> @Concurrent.Outcome[OutElem, OutErr],
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_pull((_scope, _group, _input) => {
    let ran : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[OutElem, OutErr, Unit] noraise {
      if ran.val {
        return Done(())
      }
      ran.val = true
      match run_guarded("Channel::from_async", effect) {
        Success(v) => Emit([v])
        other => Halt(other.to_cause())
      }
    }
  })
}

///|
/// Evaluate async `effect` and complete immediately with `Done(value)` without
/// emitting any elements.
#alias(from_effect_done)
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::from_async_done(
  effect : async () -> @Concurrent.Outcome[OutDone, OutErr],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((_scope, _group, _input) => {
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      match run_guarded("Channel::from_async_done", effect) {
        Success(v) => Done(v)
        other => Halt(other.to_cause())
      }
    }
  })
}

///|
/// Evaluate async `effect` for its side effect, discarding the result and
/// completing with `Done(())`.
pub fn[OutElem, A, InElem, OutErr, InErr, InDone] Channel::from_async_drain(
  effect : async () -> @Concurrent.Outcome[A, OutErr],
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_pull((_scope, _group, _input) => {
    async fn() -> ChannelStep[OutElem, OutErr, Unit] noraise {
      match run_guarded("Channel::from_async_drain", effect) {
        Success(_) => Done(())
        other => Halt(other.to_cause())
      }
    }
  })
}

///|
/// Evaluate async `effect` producing a `Take[OutElem, OutErr]`: `Chunk` emits,
/// `End` completes with `Done(())`, and `Halt` halts with its cause.
#alias(from_effect_take)
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::from_async_take(
  effect : async () -> @Concurrent.Outcome[Take[OutElem, OutErr], OutErr],
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_pull((_scope, _group, _input) => {
    let ran : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[OutElem, OutErr, Unit] noraise {
      if ran.val {
        return Done(())
      }
      ran.val = true
      match run_guarded("Channel::from_async_take", effect) {
        Success(Chunk(arr)) => if arr.is_empty() { Done(()) } else { Emit(arr) }
        Success(End) => Done(())
        Success(Halt(cause)) => Halt(cause)
        other => Halt(other.to_cause())
      }
    }
  })
}

///|
/// Bridge a push-based async producer callback into a backpressured `Channel`.
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::callback(
  producer : async (StreamEmitter[OutElem, OutErr]) -> Unit,
  buffer_size~ : Int32 = 64,
  strategy~ : CallbackStrategy = Backpressure,
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_stream(Stream::callback(producer, buffer_size~, strategy~))
}

///|
/// Bridge a push-based async producer callback emitting batched `Array[A]`
/// chunks into a backpressured `Channel`.
pub fn[A, InElem, OutErr, InErr, InDone] Channel::callback_array(
  producer : async (StreamEmitter[Array[A], OutErr]) -> Unit,
  buffer_size~ : Int32 = 64,
  strategy~ : CallbackStrategy = Backpressure,
) -> Channel[Array[A], InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_stream(Stream::callback(producer, buffer_size~, strategy~))
}

///|
/// Read batched `Array[A]` chunks from a `@State.Dequeue[A, E]` until `Done`,
/// `Failed`, or `Interrupted`.
pub fn[A, InElem, E, InErr, InDone] Channel::from_queue_array(
  dequeue : @State.Dequeue[A, E],
  max_chunk_size~ : Int32 = 64,
) -> Channel[Array[A], InElem, E, InErr, Unit, InDone] {
  let limit = clamp_positive(max_chunk_size)
  Channel::from_pull((_scope, _group, _input) => {
    let done : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[Array[A], E, Unit] noraise {
      if done.val {
        return Done(())
      }
      if @async.is_being_cancelled() {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("Channel::from_queue_array cancelled"),
          ),
        )
      }
      match dequeue.take() {
        Value(first) => {
          let batch : Array[A] = [first]
          if limit > 1 {
            let extra = dequeue.take_up_to(limit - 1)
            for item in extra {
              batch.push(item)
            }
          }
          Emit([batch])
        }
        Done => {
          done.val = true
          Done(())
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
    }
  })
}

///|
/// Read elements from an existing `@State.PubSubSubscription[A]` until it closes.
pub fn[A, InElem, OutErr, InErr, InDone] Channel::from_subscription(
  subscription : @State.PubSubSubscription[A],
) -> Channel[A, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_stream(Stream::from_subscription(subscription))
}

///|
/// Read batched `Array[A]` chunks from an existing `@State.PubSubSubscription[A]`
/// until it closes.
pub fn[A, InElem, OutErr, InErr, InDone] Channel::from_subscription_array(
  subscription : @State.PubSubSubscription[A],
  max_chunk_size~ : Int32 = 64,
) -> Channel[Array[A], InElem, OutErr, InErr, Unit, InDone] {
  let limit = clamp_positive(max_chunk_size)
  Channel::from_pull((_scope, _group, _input) => {
    let done : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[Array[A], OutErr, Unit] noraise {
      if done.val {
        return Done(())
      }
      match subscription.take() {
        Some(first) => {
          let batch : Array[A] = [first]
          if limit > 1 {
            let extra = subscription.take_up_to(limit - 1)
            for item in extra {
              batch.push(item)
            }
          }
          Emit([batch])
        }
        None => {
          done.val = true
          if @async.is_being_cancelled() {
            Halt(
              @Concurrent.Cause::interrupt(
                UserRequested("Channel::from_subscription_array cancelled"),
              ),
            )
          } else {
            Done(())
          }
        }
      }
    }
  })
}

///|
/// Subscribe to a `@State.BackpressurePubSub[A]` inside the channel's scope and
/// emit published elements until the pubsub shuts down.
pub fn[A, InElem, OutErr, InErr, InDone] Channel::from_pubsub(
  pubsub : @State.BackpressurePubSub[A],
) -> Channel[A, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_stream(Stream::from_backpressure_pubsub(pubsub))
}

///|
/// Subscribe to a `@State.BackpressurePubSub[A]` inside the channel's scope and
/// emit batched `Array[A]` chunks until the pubsub shuts down.
pub fn[A, InElem, OutErr, InErr, InDone] Channel::from_pubsub_array(
  pubsub : @State.BackpressurePubSub[A],
  max_chunk_size~ : Int32 = 64,
) -> Channel[Array[A], InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_pull((scope, group, input) => {
    let sub = match pubsub.subscribe_scoped(scope) {
      Ok(s) => s
      Err(msg) => {
        let cause : @Concurrent.Cause[OutErr] = @Concurrent.Cause::interrupt(
          UserRequested(msg),
        )
        return () => Halt(cause)
      }
    }
    Channel::from_subscription_array(sub, max_chunk_size~).to_pull(
      scope, group, input,
    )
  })
}

///|
/// Subscribe to a `@State.BackpressurePubSub[Take[A, E]]` inside the channel's
/// scope and replay `Take` values as channel steps.
pub fn[A, InElem, E, InErr, InDone] Channel::from_pubsub_take(
  pubsub : @State.BackpressurePubSub[Take[A, E]],
) -> Channel[A, InElem, E, InErr, Unit, InDone] {
  Channel::from_stream(Stream::from_pubsub_take(pubsub))
}

///|
/// Construct a `Channel` emitting outputs produced by `@Schedule.StepSchedule`.
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::from_schedule(
  schedule : @Schedule.StepSchedule[OutElem, Unit],
  clock? : @Async.AsyncClock,
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_stream(Stream::from_schedule(schedule, clock?))
}

///|
/// Unwrap an async effect that produces a `Channel` and run the resulting channel.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::unwrap(
  effect : async () -> @Concurrent.Outcome[
    Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
    OutErr,
  ],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_transform((input, scope, group) => {
    match run_guarded("Channel::unwrap", effect) {
      Success(ch) =>
        @Concurrent.Outcome::Success(ch.to_pull(scope, group, input))
      other => @Concurrent.Outcome::from_cause(other.to_cause())
    }
  })
}

///|
/// Transform every emitted element asynchronously with `f`.
pub fn[OutElem, OutElem2, InElem, OutErr, InErr, OutDone, InDone] Channel::map_async(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : async (OutElem) -> @Concurrent.Outcome[OutElem2, OutErr],
) -> Channel[OutElem2, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    async fn() -> ChannelStep[OutElem2, OutErr, OutDone] noraise {
      for ;; {
        match up() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[OutElem2] = Array(capacity=chunk.length())
              for x in chunk {
                match run_guarded("Channel::map_async", () => f(x)) {
                  Success(v) => out.push(v)
                  other => return Halt(other.to_cause())
                }
              }
              return Emit(out)
            }
          Done(d) => return Done(d)
          Halt(c) => return Halt(c)
        }
      }
    }
  })
}

///|
/// Transform the terminal `OutDone` value of `self` asynchronously via `f`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, OutDone2, InDone] Channel::map_done_async(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : async (OutDone) -> @Concurrent.Outcome[OutDone2, OutErr],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone2, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    async fn() -> ChannelStep[OutElem, OutErr, OutDone2] noraise {
      match up() {
        Emit(chunk) => Emit(chunk)
        Done(d) =>
          match run_guarded("Channel::map_done_async", () => f(d)) {
            Success(d2) => Done(d2)
            other => Halt(other.to_cause())
          }
        Halt(c) => Halt(c)
      }
    }
  })
}

///|
/// Contramap upstream input errors from `InErr2` to `InErr` via `f`.
pub fn[OutElem, InElem, OutErr, InErr, InErr2, OutDone, InDone] Channel::map_input_error(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : (InErr2) -> InErr,
) -> Channel[OutElem, InElem, OutErr, InErr2, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let adapted : ChannelInput[InElem, InErr, InDone] = ChannelInput::new(async fn() -> ChannelStep[
      InElem,
      InErr,
      InDone,
    ] noraise {
      match input.next() {
        Emit(chunk) => Emit(chunk)
        Done(d) => Done(d)
        Halt(cause) => Halt(cause.map_error(f))
      }
    })
    self.to_pull(scope, group, adapted)
  })
}

///|
/// Observe every emitted element with `f` without modifying the channel.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::tap(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : (OutElem) -> Unit,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.map_out(x => {
    f(x)
    x
  })
}

///|
/// Run `self` to completion and then continue with `other`, returning `other`'s
/// terminal `OutDone2` value.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, OutDone2, InDone] Channel::concat(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  other : Channel[OutElem, InElem, OutErr, InErr, OutDone2, InDone],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone2, InDone] {
  self.flat_map(_ => other)
}

///|
/// Run `self` to completion and then continue with the channel returned by
/// `f(done)` (receiving `self`'s terminal `OutDone` value).
pub fn[OutElem, InElem, OutErr, InErr, OutDone, OutDone2, InDone] Channel::concat_with(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : (OutDone) -> Channel[OutElem, InElem, OutErr, InErr, OutDone2, InDone],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone2, InDone] {
  self.flat_map(f)
}

///|
/// If `self` completes cleanly without emitting any element, switch to `fallback()`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::or_else_if_empty(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  fallback : () -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    let saw_any : Ref[Bool] = { val: false, }
    let fb_pull : Ref[
      (async () -> ChannelStep[OutElem, OutErr, OutDone] noraise)?,
    ] = { val: None, }
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      for ;; {
        match fb_pull.val {
          Some(fp) => return fp()
          None =>
            match up() {
              Emit(chunk) =>
                if !chunk.is_empty() {
                  saw_any.val = true
                  return Emit(chunk)
                }
              Done(d) =>
                if saw_any.val {
                  return Done(d)
                } else {
                  fb_pull.val = Some(fallback().to_pull(scope, group, input))
                }
              Halt(c) => return Halt(c)
            }
        }
      }
    }
  })
}

///|
/// Flatten a channel of inner channels sequentially.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::flatten(
  self : Channel[
    Channel[OutElem, InElem, OutErr, InErr, Unit, InDone],
    InElem,
    OutErr,
    InErr,
    OutDone,
    InDone,
  ],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.concat_map(inner => inner)
}

///|
/// Flatten a channel emitting `Array[OutElem]` batches into individual elements.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::flatten_array(
  self : Channel[Array[OutElem], InElem, OutErr, InErr, OutDone, InDone],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.map_out_chunks(chunks => {
    let out : Array[OutElem] = []
    for arr in chunks {
      for x in arr {
        out.push(x)
      }
    }
    out
  })
}

///|
/// Flatten a channel emitting `Take[OutElem, OutErr]` values, ending on `Take::End`
/// and halting on `Take::Halt`.
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::flatten_take(
  self : Channel[Take[OutElem, OutErr], InElem, OutErr, InErr, Unit, InDone],
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    let buf : Ref[Array[Take[OutElem, OutErr]]] = { val: [], }
    let idx : Ref[Int32] = { val: 0, }
    let done : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[OutElem, OutErr, Unit] noraise {
      if done.val {
        return Done(())
      }
      for ;; {
        if idx.val < buf.val.length() {
          let t = buf.val[idx.val]
          idx.val = idx.val + 1
          match t {
            Chunk(arr) => if !arr.is_empty() { return Emit(arr) }
            End => {
              done.val = true
              return Done(())
            }
            Halt(cause) => {
              if !is_cancelled_pull(cause) {
                done.val = true
              }
              return Halt(cause)
            }
          }
        } else {
          match up() {
            Emit(chunk) => {
              buf.val = chunk
              idx.val = 0
            }
            Done(_) => {
              done.val = true
              return Done(())
            }
            Halt(cause) => {
              if !is_cancelled_pull(cause) {
                done.val = true
              }
              return Halt(cause)
            }
          }
        }
      }
    }
  })
}

///|
/// Discard all emitted elements from `self`, preserving its `OutDone` and `OutErr`.
pub fn[OutElem, OutElem2, InElem, OutErr, InErr, OutDone, InDone] Channel::drain(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
) -> Channel[OutElem2, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    async fn() -> ChannelStep[OutElem2, OutErr, OutDone] noraise {
      for ;; {
        match up() {
          Emit(_) => ()
          Done(d) => return Done(d)
          Halt(c) => return Halt(c)
        }
      }
    }
  })
}

///|
/// Filter emitted elements by predicate `pred`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::filter(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  pred : (OutElem) -> Bool,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.map_out_chunks(chunk => {
    let out : Array[OutElem] = []
    for x in chunk {
      if pred(x) {
        out.push(x)
      }
    }
    out
  })
}

///|
/// Filter and transform emitted elements using `f`.
pub fn[OutElem, OutElem2, InElem, OutErr, InErr, OutDone, InDone] Channel::filter_map(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : (OutElem) -> OutElem2?,
) -> Channel[OutElem2, InElem, OutErr, InErr, OutDone, InDone] {
  self.map_out_chunks(chunk => {
    let out : Array[OutElem2] = []
    for x in chunk {
      match f(x) {
        Some(v) => out.push(v)
        None => ()
      }
    }
    out
  })
}

///|
/// Filter emitted elements asynchronously using `pred`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::filter_async(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  pred : async (OutElem) -> @Concurrent.Outcome[Bool, OutErr],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      for ;; {
        match up() {
          Emit(chunk) => {
            let out : Array[OutElem] = []
            for x in chunk {
              match run_guarded("Channel::filter_async", () => pred(x)) {
                Success(true) => out.push(x)
                Success(false) => ()
                other => return Halt(other.to_cause())
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          Done(d) => return Done(d)
          Halt(c) => return Halt(c)
        }
      }
    }
  })
}

///|
/// Filter and transform emitted elements asynchronously using `f`.
pub fn[OutElem, OutElem2, InElem, OutErr, InErr, OutDone, InDone] Channel::filter_map_async(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : async (OutElem) -> @Concurrent.Outcome[OutElem2?, OutErr],
) -> Channel[OutElem2, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    async fn() -> ChannelStep[OutElem2, OutErr, OutDone] noraise {
      for ;; {
        match up() {
          Emit(chunk) => {
            let out : Array[OutElem2] = []
            for x in chunk {
              match run_guarded("Channel::filter_map_async", () => f(x)) {
                Success(Some(v)) => out.push(v)
                Success(None) => ()
                other => return Halt(other.to_cause())
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          Done(d) => return Done(d)
          Halt(c) => return Halt(c)
        }
      }
    }
  })
}

///|
/// Filter elements inside each emitted `Array[A]` chunk, dropping chunks that
/// become empty.
pub fn[A, InElem, OutErr, InErr, OutDone, InDone] Channel::filter_array(
  self : Channel[Array[A], InElem, OutErr, InErr, OutDone, InDone],
  pred : (A) -> Bool,
) -> Channel[Array[A], InElem, OutErr, InErr, OutDone, InDone] {
  self.filter_map(arr => {
    let kept : Array[A] = []
    for x in arr {
      if pred(x) {
        kept.push(x)
      }
    }
    if kept.is_empty() {
      None
    } else {
      Some(kept)
    }
  })
}

///|
/// Filter and map elements inside each emitted `Array[A]` chunk, dropping chunks
/// that become empty.
pub fn[A, B, InElem, OutErr, InErr, OutDone, InDone] Channel::filter_map_array(
  self : Channel[Array[A], InElem, OutErr, InErr, OutDone, InDone],
  f : (A) -> B?,
) -> Channel[Array[B], InElem, OutErr, InErr, OutDone, InDone] {
  self.filter_map(arr => {
    let kept : Array[B] = []
    for x in arr {
      match f(x) {
        Some(v) => kept.push(v)
        None => ()
      }
    }
    if kept.is_empty() {
      None
    } else {
      Some(kept)
    }
  })
}

///|
/// Filter elements inside each emitted `Array[A]` chunk asynchronously.
pub fn[A, InElem, OutErr, InErr, OutDone, InDone] Channel::filter_array_async(
  self : Channel[Array[A], InElem, OutErr, InErr, OutDone, InDone],
  pred : async (A) -> @Concurrent.Outcome[Bool, OutErr],
) -> Channel[Array[A], InElem, OutErr, InErr, OutDone, InDone] {
  self.filter_map_async(arr => {
    let kept : Array[A] = []
    for x in arr {
      match run_guarded("Channel::filter_array_async", () => pred(x)) {
        Success(true) => kept.push(x)
        Success(false) => ()
        other => return @Concurrent.Outcome::from_cause(other.to_cause())
      }
    }
    if kept.is_empty() {
      @Concurrent.Outcome::Success(None)
    } else {
      @Concurrent.Outcome::Success(Some(kept))
    }
  })
}

///|
/// Filter and map elements inside each emitted `Array[A]` chunk asynchronously.
pub fn[A, B, InElem, OutErr, InErr, OutDone, InDone] Channel::filter_map_array_async(
  self : Channel[Array[A], InElem, OutErr, InErr, OutDone, InDone],
  f : async (A) -> @Concurrent.Outcome[B?, OutErr],
) -> Channel[Array[B], InElem, OutErr, InErr, OutDone, InDone] {
  self.filter_map_async(arr => {
    let kept : Array[B] = []
    for x in arr {
      match run_guarded("Channel::filter_map_array_async", () => f(x)) {
        Success(Some(v)) => kept.push(v)
        Success(None) => ()
        other => return @Concurrent.Outcome::from_cause(other.to_cause())
      }
    }
    if kept.is_empty() {
      @Concurrent.Outcome::Success(None)
    } else {
      @Concurrent.Outcome::Success(Some(kept))
    }
  })
}

///|
/// Statefully map each emitted element using `f(state, elem) -> (next_state, out)`.
pub fn[OutElem, S, OutElem2, InElem, OutErr, InErr, OutDone, InDone] Channel::map_accum(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  initial : S,
  f : (S, OutElem) -> (S, OutElem2),
) -> Channel[OutElem2, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    let state : Ref[S] = { val: initial, }
    async fn() -> ChannelStep[OutElem2, OutErr, OutDone] noraise {
      for ;; {
        match up() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[OutElem2] = Array(capacity=chunk.length())
              for x in chunk {
                let (next, y) = f(state.val, x)
                state.val = next
                out.push(y)
              }
              return Emit(out)
            }
          Done(d) => return Done(d)
          Halt(c) => return Halt(c)
        }
      }
    }
  })
}

///|
/// Running fold over emitted elements, emitting `initial` first and then every
/// intermediate accumulator state.
pub fn[OutElem, S, InElem, OutErr, InErr, OutDone, InDone] Channel::scan(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  initial : S,
  f : (S, OutElem) -> S,
) -> Channel[S, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    let state : Ref[S] = { val: initial, }
    let emitted_init : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[S, OutErr, OutDone] noraise {
      if !emitted_init.val {
        emitted_init.val = true
        return Emit([state.val])
      }
      for ;; {
        match up() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[S] = Array(capacity=chunk.length())
              for x in chunk {
                let next = f(state.val, x)
                state.val = next
                out.push(next)
              }
              return Emit(out)
            }
          Done(d) => return Done(d)
          Halt(c) => return Halt(c)
        }
      }
    }
  })
}

///|
/// Async running fold over emitted elements, emitting `initial` first and then
/// every intermediate accumulator state.
pub fn[OutElem, S, InElem, OutErr, InErr, OutDone, InDone] Channel::scan_async(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  initial : S,
  f : async (S, OutElem) -> @Concurrent.Outcome[S, OutErr],
) -> Channel[S, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    let state : Ref[S] = { val: initial, }
    let emitted_init : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[S, OutErr, OutDone] noraise {
      if !emitted_init.val {
        emitted_init.val = true
        return Emit([state.val])
      }
      for ;; {
        match up() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[S] = Array(capacity=chunk.length())
              for x in chunk {
                match
                  run_guarded("Channel::scan_async", () => f(state.val, x)) {
                  Success(next) => {
                    state.val = next
                    out.push(next)
                  }
                  other => return Halt(other.to_cause())
                }
              }
              return Emit(out)
            }
          Done(d) => return Done(d)
          Halt(c) => return Halt(c)
        }
      }
    }
  })
}
