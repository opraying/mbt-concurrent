/// - **Overlay**: raii-async — Scoped chunked pull-based `Stream[A, E]`, `Pull[A, E]`, `PullStep[A, E]`, and core constructors.

///|
/// Single pull outcome distinguishing a non-empty emitted chunk (`Emit`),
/// clean end-of-stream (`End`), and lossless failure/interruption/defect (`Halt`).
/// `End` is never conflated with the typed error channel `E`.
#derive(Eq, @debug.Debug)
pub(all) enum PullStep[A, E] {
  Emit(Array[A])
  End
  Halt(@Concurrent.Cause[E])
}

///|
pub impl[A : @debug.Debug, E : @debug.Debug] Show for PullStep[A, E] with fn output(
  self,
  logger,
) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend PullStep with Show::{output}

///|
/// Stateful pull cursor produced by opening a `Stream[A, E]` inside an `@Async.AsyncScope`
/// and `@async.TaskGroup`. Repeated calls to `Pull::next` yield chunks until `End` or `Halt`.
pub struct Pull[A, E] {
  priv next_fn : async () -> PullStep[A, E]
}

///|
/// Construct a `Pull[A, E]` from an async step closure.
pub fn[A, E] Pull::new(next_fn : async () -> PullStep[A, E]) -> Pull[A, E] {
  { next_fn, }
}

///|
/// Pull the next `PullStep[A, E]` from this cursor.
pub async fn[A, E] Pull::next(self : Pull[A, E]) -> PullStep[A, E] noraise {
  match
    (@async.handle_cancellation(() => (self.next_fn)()) catch {
      err =>
        Some(
          Halt(
            @Concurrent.Cause::die({
              message: "Pull::next raised: \{@debug.to_string(err)}",
              location: "Pull::next",
            }),
          ),
        )
    }) {
    Some(step) => step
    None =>
      Halt(@Concurrent.Cause::interrupt(UserRequested("Pull::next cancelled")))
  }
}

///|
/// Create a `Pull[A, E]` that immediately signals `End`.
pub fn[A, E] Pull::empty() -> Pull[A, E] {
  Pull::new(() => End)
}

///|
/// Create a `Pull[A, E]` that yields `Halt(cause)` once and `End` thereafter.
pub fn[A, E] Pull::halt(cause : @Concurrent.Cause[E]) -> Pull[A, E] {
  let emitted : Ref[Bool] = { val: false, }
  Pull::new(() => {
    if emitted.val {
      End
    } else {
      emitted.val = true
      Halt(cause)
    }
  })
}

///|
/// Scoped, chunked, pull-based asynchronous stream producing elements of type `A`
/// and typed domain failures of type `E`.
///
/// Opening a stream attaches all acquired resources and background producer fibers
/// to the supplied `@Async.AsyncScope`, guaranteeing deterministic cancellation and
/// LIFO finalization on normal completion, early `take(n)`, failure, or cancellation.
pub struct Stream[A, E] {
  priv open_fn : async (@Async.AsyncScope, @async.TaskGroup) -> Pull[A, E]
  /// For a concatenation, the streams it runs in order (themselves possibly
  /// concatenations); empty for every other stream. `concat` and
  /// `concat_all` flatten through it so nested concatenations pull in
  /// constant time per chunk.
  priv concat_parts : Array[Stream[A, E]]
}

///|
/// Construct a `Stream[A, E]` from a scoped pull factory.
pub fn[A, E] Stream::from_pull(
  open_fn : async (@Async.AsyncScope, @async.TaskGroup) -> Pull[A, E],
) -> Stream[A, E] {
  { open_fn, concat_parts: [], }
}

///|
/// Open this `Stream[A, E]` within `scope` and `group`, returning a live `Pull[A, E]`
/// whose resources and background producer fibers are bound to `scope`.
pub async fn[A, E] Stream::to_pull(
  self : Stream[A, E],
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
) -> Pull[A, E] noraise {
  if @async.is_being_cancelled() {
    return Pull::halt(
      @Concurrent.Cause::interrupt(UserRequested("stream open cancelled")),
    )
  }
  if scope.is_closed() {
    return Pull::halt(
      @Concurrent.Cause::die({
        message: "cannot open stream: async scope already closed",
        location: "Stream::to_pull",
      }),
    )
  }
  match
    (@async.handle_cancellation(() => (self.open_fn)(scope, group)) catch {
      err =>
        Some(
          Pull::halt(
            @Concurrent.Cause::die({
              message: "Stream::to_pull raised: \{@debug.to_string(err)}",
              location: "Stream::to_pull",
            }),
          ),
        )
    }) {
    Some(pull) => pull
    None =>
      Pull::halt(
        @Concurrent.Cause::interrupt(UserRequested("stream open cancelled")),
      )
  }
}

///|
/// Open this `Stream[A, E]` inside a fresh managed `@Async.AsyncScope` and `@async.TaskGroup`,
/// invoke `body(pull)`, and deterministically close the scope (cancelling producers and
/// running all finalizers) before returning.
pub async fn[A, E, B] Stream::with_pull(
  self : Stream[A, E],
  body : async (Pull[A, E]) -> @Concurrent.Outcome[B, E],
) -> @Concurrent.Outcome[B, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("stream with_pull cancelled before start"),
    )
  }
  let scope = @Async.AsyncScope::new()
  let primary_ref : Ref[@Concurrent.Outcome[B, E]] = {
    val: @Concurrent.Outcome::Interrupted(
      UserRequested("stream with_pull cancelled"),
    ),
  }
  let cleanup_ref : Ref[Array[@Concurrent.CleanupFailure]] = { val: [], }
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let body_status = @async.handle_cancellation(() => {
        let pull = self.to_pull(scope, group)
        primary_ref.val = body(pull)
      }) catch {
        err => {
          primary_ref.val = @Concurrent.Outcome::Defect({
            message: "stream with_pull raised: \{@debug.to_string(err)}",
            location: "Stream::with_pull",
          })
          Some(())
        }
      }
      if body_status is None {
        primary_ref.val = @Concurrent.Outcome::Interrupted(
          UserRequested("stream with_pull cancelled"),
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
          message: "stream with_pull task group raised: \{@debug.to_string(err)}",
          location: "Stream::with_pull",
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
  primary_ref.val.attach_cleanup_failures(
    cleanup_ref.val[:],
    location="Stream::with_pull",
  )
}

///|
fn[E] cause_to_exit_status(
  cause : @Concurrent.Cause[E],
) -> @Concurrent.ExitStatus {
  let out : @Concurrent.Outcome[Unit, E] = @Concurrent.Outcome::from_cause(
    cause,
  )
  out.exit_status()
}

///|
fn[E, E2] recast_non_fail_cause(
  cause : @Concurrent.Cause[E],
) -> @Concurrent.Cause[E2] {
  let reasons : Array[@Concurrent.Reason[E2]] = []
  for r in cause.reasons {
    match r {
      Die(d) => reasons.push(Die(d))
      Interrupt(c) => reasons.push(Interrupt(c))
      Cleanup(cf) => reasons.push(Cleanup(cf))
      Fail(_) => ()
    }
  }
  { reasons, }
}

///|
fn clamp_positive(n : Int32) -> Int32 {
  if n <= 0 {
    1
  } else {
    n
  }
}

///|
fn[D : @Concurrent.ToDuration] duration_to_ms_i32(duration : D) -> Int32 {
  match duration.to_duration().to_millis() {
    Some(ms) =>
      if ms <= 0L {
        0
      } else if ms > 2_147_483_647L {
        2_147_483_647
      } else {
        ms.to_int()
      }
    None => 2_147_483_647
  }
}

///|
/// Construct an empty `Stream[A, E]` that emits zero elements and terminates cleanly.
pub fn[A, E] Stream::empty() -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => Pull::empty())
}

///|
/// Construct a single-element `Stream[A, E]` emitting `value`.
pub fn[A, E] Stream::succeed(value : A) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    let emitted : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if emitted.val {
        End
      } else {
        emitted.val = true
        Emit([value])
      }
    })
  })
}

///|
/// Construct a `Stream[A, E]` that immediately halts with typed failure `err`.
pub fn[A, E] Stream::fail(err : E) -> Stream[A, E] {
  Stream::fail_cause(@Concurrent.Cause::fail(err))
}

///|
/// Construct a `Stream[A, E]` that immediately halts with lossless `cause`.
pub fn[A, E] Stream::fail_cause(cause : @Concurrent.Cause[E]) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => Pull::halt(cause))
}

///|
/// Construct a `Stream[A, E]` that immediately halts with an unexpected defect.
pub fn[A, E] Stream::die(
  message : String,
  location~ : String = "Stream::die",
) -> Stream[A, E] {
  Stream::fail_cause(@Concurrent.Cause::die({ message, location, }))
}

///|
/// Construct a chunked `Stream[A, E]` from an `ArrayView[A]` snapshot, emitting
/// contiguous slices of size `chunk_size` (clamped to `>= 1`).
#alias(from_array)
#alias(make)
pub fn[A, E] Stream::from_view(
  items : ArrayView[A],
  chunk_size~ : Int32 = 4096,
) -> Stream[A, E] {
  let snapshot = items.to_owned()
  let size = clamp_positive(chunk_size)
  Stream::from_pull((_scope, _group) => {
    let cursor : Ref[Int32] = { val: 0, }
    let total = snapshot.length()
    Pull::new(() => {
      if @async.is_being_cancelled() {
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("from_view pull cancelled"),
          ),
        )
      }
      if cursor.val >= total {
        return End
      }
      let start = cursor.val
      let end_idx = if start + size < total { start + size } else { total }
      let chunk : Array[A] = Array(capacity=end_idx - start)
      for i in start..<end_idx {
        chunk.push(snapshot[i])
      }
      cursor.val = end_idx
      Emit(chunk)
    })
  })
}

///|
/// Replay state shared by every run of one `Stream::from_iter` stream.
priv struct IterReplay[A] {
  iter : Iter[A]
  cache : Array[A]
  cap : Int32
  mut exhausted : Bool
  mut owner : Int32?
  mut runs : Int32
  mut beyond : Int32
}

///|
/// Construct a lazy chunked `Stream[A, E]` from an `Iter[A]`, pulling at most
/// `chunk_size` elements per step without eagerly materializing the iterator.
///
/// An `Iter` is single-pass, while a `Stream` is a re-runnable description
/// (Effect's `Stream.fromIterable` re-iterates its iterable on every run).
/// So the first `replay_limit` elements pulled (default 4096) are kept and
/// replayed by later runs: `retry`, `repeat`, a second `run_collect`, or
/// the same stream used twice in `zip`/`merge` see the same elements. Past
/// that bound the iterator is read by one run only, and any other run that
/// needs those elements halts with a defect rather than silently seeing
/// nothing; memory stays bounded for long or infinite iterators. Use
/// `Stream::from_iterable` to rebuild the iterator on every run instead.
pub fn[A, E] Stream::from_iter(
  iter : Iter[A],
  chunk_size~ : Int32 = 64,
  replay_limit~ : Int32 = 4096,
) -> Stream[A, E] {
  let size = clamp_positive(chunk_size)
  let cap = if replay_limit > 0 { replay_limit } else { 0 }
  let st : IterReplay[A] = {
    iter,
    cache: [],
    cap,
    exhausted: false,
    owner: None,
    runs: 0,
    beyond: 0,
  }
  Stream::from_pull((_scope, _group) => {
    let id = st.runs
    st.runs = st.runs + 1
    let cursor : Ref[Int32] = { val: 0, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if @async.is_being_cancelled() {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("from_iter pull cancelled"),
          ),
        )
      }
      if done.val {
        return End
      }
      // replay (and extend) the bounded cache
      if cursor.val >= st.cache.length() &&
        !st.exhausted &&
        st.cache.length() < st.cap {
        let want = size.min(st.cap - st.cache.length())
        for _ in 0..<want {
          match st.iter.next() {
            Some(v) => st.cache.push(v)
            None => {
              st.exhausted = true
              break
            }
          }
        }
      }
      if cursor.val < st.cache.length() {
        let start = cursor.val
        let end_idx = (start + size).min(st.cache.length())
        cursor.val = end_idx
        return Emit(st.cache[start:end_idx].to_owned())
      }
      if st.exhausted {
        done.val = true
        return End
      }
      // single-pass remainder: only one run may read it
      match st.owner {
        None => st.owner = Some(id)
        Some(o) if o != id => {
          done.val = true
          return Halt(
            @Concurrent.Cause::die({
              message: "Stream::from_iter: the Iter was already read by another run of this stream; an Iter is single-pass, so build re-runnable streams with Stream::from_iterable(() => ...) or Stream::from_view",
              location: "Stream::from_iter",
            }),
          )
        }
        Some(_) => ()
      }
      let chunk : Array[A] = []
      for _ in 0..<size {
        match st.iter.next() {
          Some(v) => chunk.push(v)
          None => {
            done.val = true
            // nothing lay past the replay bound: every run may end here
            if st.beyond + chunk.length() == 0 {
              st.exhausted = true
            }
            break
          }
        }
      }
      st.beyond = st.beyond + chunk.length()
      if chunk.is_empty() {
        End
      } else {
        Emit(chunk)
      }
    })
  })
}

///|
/// Construct a re-runnable lazy chunked `Stream[A, E]` from an iterator
/// factory (Effect `Stream.fromIterable`): every run calls `make()` for a
/// fresh `Iter[A]` and pulls at most `chunk_size` elements per step.
pub fn[A, E] Stream::from_iterable(
  make : () -> Iter[A],
  chunk_size~ : Int32 = 64,
) -> Stream[A, E] {
  let size = clamp_positive(chunk_size)
  Stream::from_pull((_scope, _group) => {
    let iter = make()
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if @async.is_being_cancelled() {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("from_iterable pull cancelled"),
          ),
        )
      }
      if done.val {
        return End
      }
      let chunk : Array[A] = []
      for _ in 0..<size {
        match iter.next() {
          Some(v) => chunk.push(v)
          None => {
            done.val = true
            break
          }
        }
      }
      if chunk.is_empty() {
        End
      } else {
        Emit(chunk)
      }
    })
  })
}

///|
/// Construct a chunked integer range `Stream[Int32, E]` over `[start, end)` with
/// step `step` (supports positive ascending and negative descending steps; `step == 0` yields empty).
pub fn[E] Stream::range(
  start : Int32,
  end : Int32,
  step~ : Int32 = 1,
  chunk_size~ : Int32 = 4096,
) -> Stream[Int32, E] {
  if step == 0 {
    return Stream::empty()
  }
  let size = clamp_positive(chunk_size)
  Stream::from_pull((_scope, _group) => {
    let cur : Ref[Int32] = { val: start, }
    Pull::new(() => {
      if @async.is_being_cancelled() {
        return Halt(
          @Concurrent.Cause::interrupt(UserRequested("range pull cancelled")),
        )
      }
      let has_more = if step > 0 { cur.val < end } else { cur.val > end }
      if !has_more {
        return End
      }
      let chunk : Array[Int32] = []
      for _ in 0..<size {
        let ok = if step > 0 { cur.val < end } else { cur.val > end }
        if !ok {
          break
        }
        chunk.push(cur.val)
        cur.val = cur.val + step
      }
      if chunk.is_empty() {
        End
      } else {
        Emit(chunk)
      }
    })
  })
}

///|
/// Construct a lazy `Stream[A, E]` by repeatedly applying synchronous state transition
/// `step(state) -> (element, next_state)?` until `None`.
pub fn[S, A, E] Stream::unfold(
  initial : S,
  step : (S) -> (A, S)?,
) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    let state : Ref[S] = { val: initial, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if @async.is_being_cancelled() {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(UserRequested("unfold pull cancelled")),
        )
      }
      if done.val {
        return End
      }
      match step(state.val) {
        Some((a, next)) => {
          state.val = next
          Emit([a])
        }
        None => {
          done.val = true
          End
        }
      }
    })
  })
}

///|
/// Construct a lazy async `Stream[A, E]` by repeatedly invoking `step(state)` under
/// cancellation awareness until `Success(None)` or a halting `Outcome`.
pub fn[S, A, E] Stream::unfold_async(
  initial : S,
  step : async (S) -> @Concurrent.Outcome[(A, S)?, E],
) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    let state : Ref[S] = { val: initial, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      if @async.is_being_cancelled() {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("unfold_async pull cancelled"),
          ),
        )
      }
      let out : @Concurrent.Outcome[(A, S)?, E] = match
        (@async.handle_cancellation(() => step(state.val)) catch {
          err =>
            Some(
              @Concurrent.Outcome::Defect({
                message: "unfold_async step raised: \{@debug.to_string(err)}",
                location: "Stream::unfold_async",
              }),
            )
        }) {
        Some(o) => o
        None =>
          @Concurrent.Outcome::Interrupted(
            UserRequested("unfold_async step cancelled"),
          )
      }
      match out {
        Success(Some((a, next))) => {
          state.val = next
          Emit([a])
        }
        Success(None) => {
          done.val = true
          End
        }
        other => {
          done.val = true
          Halt(other.to_cause())
        }
      }
    })
  })
}

///|
/// Construct an infinite `Stream[A, E]` that yields `value` on every pull.
pub fn[A, E] Stream::repeat_value(value : A) -> Stream[A, E] {
  Stream::from_pull((_scope, _group) => {
    Pull::new(() => {
      if @async.is_being_cancelled() {
        Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("repeat_value pull cancelled"),
          ),
        )
      } else {
        Emit([value])
      }
    })
  })
}

///|
/// Construct an infinite `Stream[Unit, E]` that emits immediately on the first pull
/// and sleeps `interval` before each subsequent emission.
/// Accepts any `@Concurrent.ToDuration` (`Duration`, `Int32`/`Int64`/`Double` milliseconds).
pub fn[E, D : @Concurrent.ToDuration] Stream::tick(
  interval : D,
) -> Stream[Unit, E] {
  let delay = duration_to_ms_i32(interval)
  Stream::from_pull((_scope, _group) => {
    let first : Ref[Bool] = { val: true, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      if @async.is_being_cancelled() {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(UserRequested("tick pull cancelled")),
        )
      }
      if first.val {
        first.val = false
        return Emit([()])
      }
      if delay > 0 {
        let slept = @async.handle_cancellation(() => @async.sleep(delay)) catch {
          _ => None
        }
        if slept is None {
          done.val = true
          return Halt(
            @Concurrent.Cause::interrupt(UserRequested("tick sleep cancelled")),
          )
        }
      }
      Emit([()])
    })
  })
}

///|
/// Subscribe to an `@Async.PubSub[A]` inside the stream's `@Async.AsyncScope`,
/// automatically unsubscribing when the stream ends, fails, or is cancelled early.
pub fn[A, E] Stream::from_pubsub(pubsub : @Async.PubSub[A]) -> Stream[A, E] {
  Stream::from_pull((scope, _group) => {
    let sub = pubsub.subscribe()
    ignore(
      scope.add_finalizer_or_run("Stream::from_pubsub", _exit => {
        sub.unsubscribe()
        Ok(())
      }),
    )
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      if @async.is_being_cancelled() {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("from_pubsub pull cancelled"),
          ),
        )
      }
      match sub.recv() {
        Some(v) => Emit([v])
        None => {
          done.val = true
          if @async.is_being_cancelled() {
            Halt(
              @Concurrent.Cause::interrupt(
                UserRequested("from_pubsub recv cancelled"),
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
/// Acquire a resource inside the stream's `@Async.AsyncScope` under cancellation
/// protection, register its exit-aware `release` finalizer atomically, and emit
/// the acquired resource as a single-element `Stream[A, E]`.
/// Compose with `flat_map` to stream from the acquired handle while keeping its
/// lifetime bound to the enclosing scope.
pub fn[A, E] Stream::scoped_acquire_release(
  acquire : async () -> @Concurrent.Outcome[A, E],
  release : async (A, @Concurrent.ExitStatus) -> Result[Unit, String],
  resource~ : String = "stream.resource",
  cleanup_timeout_ms~ : Int32 = 5000,
) -> Stream[A, E] {
  Stream::from_pull((scope, _group) => {
    let acquired = scope.acquire_release(
      resource,
      acquire,
      release,
      cleanup_timeout_ms~,
    )
    match acquired {
      Success(r) => {
        let emitted : Ref[Bool] = { val: false, }
        Pull::new(() => {
          if emitted.val {
            End
          } else {
            emitted.val = true
            Emit([r])
          }
        })
      }
      other => Pull::halt(other.to_cause())
    }
  })
}
