/// - **Overlay**: raii-async — Effect v4 parity `Stream` constructors (`sync`, `suspend`, `never`, `iterate`, `from_arrays`, effectful iterables, pubsub/subscription bridges).

///|
/// Defer construction of a stream until it is opened; `f` runs once per run.
pub fn[A, E] Stream::suspend(f : () -> Stream[A, E]) -> Stream[A, E] {
  Stream::from_pull((scope, group) => f().to_pull(scope, group))
}

///|
/// Single-element stream whose value is computed lazily by `f` each time the
/// stream is opened.
pub fn[A, E] Stream::sync(f : () -> A) -> Stream[A, E] {
  Stream::suspend(() => Stream::succeed(f()))
}

///|
/// Stream that fails with the typed error computed lazily by `f` when opened.
pub fn[A, E] Stream::fail_sync(f : () -> E) -> Stream[A, E] {
  Stream::suspend(() => Stream::fail(f()))
}

///|
/// Stream that halts with the cause computed lazily by `f` when opened.
pub fn[A, E] Stream::fail_cause_sync(
  f : () -> @Concurrent.Cause[E],
) -> Stream[A, E] {
  Stream::suspend(() => Stream::fail_cause(f()))
}

///|
/// Stream that never emits and never ends; it only terminates when the consumer
/// is interrupted or its scope is closed.
pub fn[A, E] Stream::never() -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    latched_pull(() => {
      let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
      ignore(gate.wait())
      Halt(
        @Concurrent.Cause::interrupt(UserRequested("Stream::never cancelled")),
      )
    })
  })
}

///|
/// Infinite stream `initial, f(initial), f(f(initial)), ...`. `f` is applied
/// lazily, one step per pulled element.
pub fn[A, E] Stream::iterate(initial : A, f : (A) -> A) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    let next : Ref[A?] = { val: None, }
    Pull::new(() => {
      if @async.is_being_cancelled() {
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("Stream::iterate cancelled"),
          ),
        )
      }
      let value = match next.val {
        None => initial
        Some(prev) => f(prev)
      }
      next.val = Some(value)
      Emit([value])
    })
  })
}

///|
/// Emit every non-empty array of `arrays` as one chunk, in order.
pub fn[A, E] Stream::from_arrays(arrays : ArrayView[Array[A]]) -> Stream[A, E] {
  let snapshot : Array[Array[A]] = []
  for arr in arrays {
    if !arr.is_empty() {
      snapshot.push(arr.copy())
    }
  }
  Stream::from_pull((_scope, _group) => {
    let idx : Ref[Int32] = { val: 0, }
    Pull::new(() => {
      if idx.val >= snapshot.length() {
        return End
      }
      let chunk = snapshot[idx.val]
      idx.val = idx.val + 1
      Emit(chunk.copy())
    })
  })
}

///|
/// Evaluate `effect` when the stream is opened and emit the elements of the
/// array it produces as a single chunk.
pub fn[A, E] Stream::from_array_async(
  effect : async () -> @Concurrent.Outcome[Array[A], E],
) -> Stream[A, E] {
  Stream::unwrap(() => effect().map(arr => Stream::from_arrays([arr][:])))
}

///|
/// Evaluate `effect` when the stream is opened and lazily emit the elements of
/// the iterator it produces.
pub fn[A, E] Stream::from_iter_async(
  effect : async () -> @Concurrent.Outcome[Iter[A], E],
  chunk_size~ : Int32 = 64,
) -> Stream[A, E] {
  Stream::unwrap(() => effect().map(it => Stream::from_iter(it, chunk_size~)))
}

///|
/// Evaluate `effect` repeatedly, emitting the elements of every iterator it
/// produces, until it fails or the consumer stops.
pub fn[A, E] Stream::from_iter_async_repeat(
  effect : async () -> @Concurrent.Outcome[Iter[A], E],
) -> Stream[A, E] {
  Stream::repeat_effect(effect).flatten_iter()
}

///|
/// Run `effect` for its side effect when the stream is pulled, emitting nothing.
/// The stream ends when `effect` succeeds and halts with its cause otherwise.
pub fn[A, B, E] Stream::from_async_drain(
  effect : async () -> @Concurrent.Outcome[B, E],
) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    latched_pull(() => {
      match run_guarded("Stream::from_async_drain", effect) {
        Success(_) => End
        other => Halt(other.to_cause())
      }
    })
  })
}

///|
/// Read elements from an existing pubsub subscription until it is closed. The
/// subscription is owned by the caller and is not unsubscribed by the stream;
/// one element is taken per pull so an early exit never drops buffered elements.
pub fn[A, E] Stream::from_subscription(
  subscription : @State.PubSubSubscription[A],
) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    latched_pull(() => {
      match subscription.take() {
        Some(v) => Emit([v])
        None =>
          if @async.is_being_cancelled() {
            Halt(
              @Concurrent.Cause::interrupt(
                UserRequested("Stream::from_subscription cancelled"),
              ),
            )
          } else {
            End
          }
      }
    })
  })
}

///|
/// Subscribe to a pubsub of `Take` values for the lifetime of the stream and
/// replay them as a stream: `Chunk` emits, `End` ends, `Halt` fails.
pub fn[A, E] Stream::from_pubsub_take(
  pubsub : @State.BackpressurePubSub[Take[A, E]],
) -> Stream[A, E] {
  Stream::from_pull((scope, _group) => {
    let sub = match pubsub.subscribe_scoped(scope) {
      Ok(s) => s
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    latched_pull(() => {
      for ;; {
        match sub.take() {
          Some(Chunk(arr)) => if !arr.is_empty() { return Emit(arr) }
          Some(End) => return End
          Some(Halt(cause)) => return Halt(cause)
          None =>
            if @async.is_being_cancelled() {
              return Halt(
                @Concurrent.Cause::interrupt(
                  UserRequested("Stream::from_pubsub_take cancelled"),
                ),
              )
            } else {
              return End
            }
        }
      }
    })
  })
}

///|
/// Run this stream inside its own forked scope, so its resources are released as
/// soon as it ends or fails instead of when the enclosing scope closes.
pub fn[A, E] Stream::scoped(self : Stream[A, E]) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    match SubPull::open(self, scope, group) {
      Ok(sub) => latched_pull(() => sub.next())
      Err(cause) => Pull::halt(cause)
    }
  })
}

///|
/// Low-level transformation of the opened pull of this stream. `f` receives the
/// upstream pull together with the scope and task group the result is bound to.
pub fn[A, E, B, E2] Stream::transform_pull(
  self : Stream[A, E],
  f : async (Pull[A, E], @Async.AsyncScope, @async.TaskGroup) -> Pull[B, E2],
) -> Stream[B, E2] {
  Stream::from_pull((scope, group) => {
    f(self.to_pull(scope, group), scope, group)
  })
}
