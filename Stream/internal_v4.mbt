/// - **Overlay**: raii-async — Internal helpers shared by the Effect-v4 parity operators (guarded user callbacks, forked sub-stream cursors).

///|
/// Run a user callback, converting a raised error into `Defect` and coroutine
/// cancellation into `Interrupted` so callers never observe a raise.
async fn[A, E] run_guarded(
  label : String,
  f : async () -> @Concurrent.Outcome[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(UserRequested("\{label} cancelled"))
  }
  match
    (@async.handle_cancellation(() => f()) catch {
      err =>
        Some(
          @Concurrent.Outcome::Defect({
            message: "\{label} raised: \{@debug.to_string(err)}",
            location: label,
          }),
        )
    }) {
    Some(o) => o
    None =>
      @Concurrent.Outcome::Interrupted(UserRequested("\{label} cancelled"))
  }
}

///|
/// Cursor over a stream opened in its own forked child scope, so the sub-stream
/// can be finalized as soon as it is no longer needed (not when the parent closes).
priv struct SubPull[A, E] {
  pull : Pull[A, E]
  scope : @Async.AsyncScope
  mut closed : Bool
}

///|
/// Open `stream` inside a fresh child of `parent`.
async fn[A, E, E2] SubPull::open(
  stream : Stream[A, E],
  parent : @Async.AsyncScope,
  group : @async.TaskGroup,
) -> Result[SubPull[A, E], @Concurrent.Cause[E2]] noraise {
  match parent.fork() {
    Ok(child) =>
      Ok({ pull: stream.to_pull(child, group), scope: child, closed: false, })
    Err(msg) => Err(@Concurrent.Cause::interrupt(UserRequested(msg)))
  }
}

///|
/// Close the child scope (idempotent), running the sub-stream finalizers.
async fn[A, E] SubPull::close(
  self : SubPull[A, E],
  exit : @Concurrent.ExitStatus,
) -> Unit noraise {
  if !self.closed {
    self.closed = true
    ignore(self.scope.close_sequential(exit, 5000))
  }
}

///|
/// Pull the next step, closing the child scope on `End` / `Halt`.
async fn[A, E] SubPull::next(self : SubPull[A, E]) -> PullStep[A, E] noraise {
  if self.closed {
    return End
  }
  for ;; {
    match self.pull.next() {
      Emit(chunk) => if !chunk.is_empty() { return Emit(chunk) }
      End => {
        self.close(Succeeded)
        return End
      }
      Halt(cause) => {
        self.close(cause_to_exit_status(cause))
        return Halt(cause)
      }
    }
  }
}

///|
/// A `Pull` that reports `End` forever once it has reported `End` or `Halt`.
fn[A, E] latched_pull(step : async () -> PullStep[A, E]) -> Pull[A, E] {
  let done : Ref[Bool] = { val: false, }
  Pull::new(() => {
    if done.val {
      return End
    }
    match step() {
      Emit(c) => Emit(c)
      End => {
        done.val = true
        End
      }
      Halt(c) => {
        if !is_cancelled_pull(c) {
          done.val = true
        }
        Halt(c)
      }
    }
  })
}

///|
/// `true` when `cause` is a pure interruption reported because the *current* pull
/// was cancelled (as opposed to the upstream terminating with an interrupt).
/// Stateful pull operators must not latch terminal state (nor drop buffered input)
/// on such a halt: the pull was abandoned mid-flight, not finished, and the
/// consumer may pull again (e.g. after a `with_timeout` around `Pull::next`).
fn[E] is_cancelled_pull(cause : @Concurrent.Cause[E]) -> Bool {
  cause.is_interrupted_only() && @async.is_being_cancelled()
}

///|
/// Wait for `task` under cancellation protection, swallowing its failure.
async fn join_quietly(task : @async.Task[Unit]) -> Unit noraise {
  @async.protect_from_cancel(() => ignore(task.wait())) catch {
    _ => ()
  }
}

///|
/// Cancel every task and wait until each has fully unwound (finalizers included).
async fn cancel_and_join(tasks : Array[@async.Task[Unit]]) -> Unit noraise {
  for t in tasks {
    t.cancel()
  }
  for t in tasks {
    join_quietly(t)
  }
}

///|
/// Wait for `task` while staying cancellable. Returns `false` if the waiter was
/// cancelled before the task finished.
async fn await_task(task : @async.Task[Unit]) -> Bool noraise {
  match
    (@async.handle_cancellation(() => ignore(task.wait())) catch {
      _ => Some(())
    }) {
    Some(_) => true
    None => false
  }
}

///|
/// Put into a bounded async queue; `false` when the queue is closed or the
/// caller is cancelled.
async fn[T] put_quietly(q : @aqueue.Queue[T], value : T) -> Bool noraise {
  match
    (@async.handle_cancellation(() => {
      q.put(value)
      true
    }) catch {
      _ => Some(false)
    }) {
    Some(ok) => ok
    None => false
  }
}

///|
/// Run `stream` to completion inside a private scope and task group, handing
/// each non-empty chunk to `on_chunk` (which returns `false` to stop). The
/// private scope is always closed before returning. Returns `None` after a clean
/// end and `Some(cause)` after a halt, a stop request or cancellation.
async fn[A, E] drive_stream(
  stream : Stream[A, E],
  label : String,
  on_chunk : async (Array[A]) -> Bool,
) -> @Concurrent.Cause[E]? noraise {
  let prod_scope = @Async.AsyncScope::new()
  let result : Ref[@Concurrent.Cause[E]?] = { val: None, }
  let exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
  let stop = fn(reason : String) {
    exit.val = Interrupted(UserRequested(reason))
    result.val = Some(@Concurrent.Cause::interrupt(UserRequested(reason)))
  }
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(up_group => {
      let inner = @async.handle_cancellation(() => {
        let up = stream.to_pull(prod_scope, up_group)
        for ;; {
          if @async.is_being_cancelled() {
            stop("\{label} cancelled")
            break
          }
          match up.next() {
            Emit(chunk) =>
              if !chunk.is_empty() && !on_chunk(chunk) {
                stop("\{label} stopped by consumer")
                break
              }
            End => break
            Halt(cause) => {
              exit.val = cause_to_exit_status(cause)
              result.val = Some(cause)
              break
            }
          }
        }
      }) catch {
        err => {
          let defect : @Concurrent.Defect = {
            message: "\{label} raised: \{@debug.to_string(err)}",
            location: label,
          }
          exit.val = Defected(defect)
          result.val = Some(@Concurrent.Cause::die(defect))
          Some(())
        }
      }
      if inner is None {
        stop("\{label} cancelled")
      }
      ignore(prod_scope.close_sequential(exit.val, 5000))
    })
  }) catch {
    _ => None
  }
  if !prod_scope.is_closed() {
    if result.val is None {
      stop("\{label} cancelled")
    }
    ignore(prod_scope.close_sequential(exit.val, 5000))
  }
  result.val
}

///|
/// Consumer side of a fan-in queue of `MergeMsg`: `Chunk` emits, `ProducerDone`
/// ends and `ProducerHalt` fails the resulting pull.
fn[A, E] merge_queue_pull(
  q : @aqueue.Queue[MergeMsg[A, E]],
  label : String,
) -> Pull[A, E] {
  latched_pull(() => {
    let mut msg : MergeMsg[A, E]? = None
    let status = @async.handle_cancellation(() => msg = Some(q.get())) catch {
      _ => Some(())
    }
    if status is None {
      return Halt(
        @Concurrent.Cause::interrupt(UserRequested("\{label} cancelled")),
      )
    }
    match msg {
      Some(Chunk(c)) => Emit(c)
      Some(ProducerDone) | None => End
      Some(ProducerHalt(cause)) => Halt(cause)
    }
  })
}

///|
/// Element-at-a-time view over a chunked pull. Sinks fed through `pull()` can
/// never over-consume, so whatever they did not take stays available through
/// `leftover()` — this is how Effect's sink leftovers are represented here.
priv struct ElemFeed[A, E] {
  up : Pull[A, E]
  buf : @deque.Deque[A]
  mut ended : Bool
}

///|
fn[A, E] ElemFeed::new(up : Pull[A, E]) -> ElemFeed[A, E] {
  { up, buf: @deque.Deque([]), ended: false, }
}

///|
/// Next element, `End`, or `Halt` (reported once, then `End`).
async fn[A, E] ElemFeed::next(self : ElemFeed[A, E]) -> PullStep[A, E] noraise {
  for ;; {
    if self.buf.pop_front() is Some(x) {
      return Emit([x])
    }
    if self.ended {
      return End
    }
    match self.up.next() {
      Emit(chunk) =>
        for x in chunk {
          self.buf.push_back(x)
        }
      End => {
        self.ended = true
        return End
      }
      Halt(cause) => {
        self.ended = true
        return Halt(cause)
      }
    }
  }
}

///|
fn[A, E] ElemFeed::pull(self : ElemFeed[A, E]) -> Pull[A, E] {
  Pull::new(() => self.next())
}

///|
/// Push unconsumed leftover elements back onto the front of this feed, preserving order.
fn[A, E] ElemFeed::prepend_leftover(
  self : ElemFeed[A, E],
  items : Array[A],
) -> Unit {
  let mut i = items.length() - 1
  while i >= 0 {
    self.buf.push_front(items[i])
    i = i - 1
  }
}

///|
/// Elements of the current chunk that were not handed out yet (and clears them).
fn[A, E] ElemFeed::leftover(self : ElemFeed[A, E]) -> Array[A] {
  let out : Array[A] = Array(capacity=self.buf.length())
  while self.buf.pop_front() is Some(x) {
    out.push(x)
  }
  out
}

///|
fn[A] slice_from(chunk : Array[A], start : Int32) -> Array[A] {
  if start >= chunk.length() {
    return []
  }
  let out : Array[A] = Array(capacity=chunk.length() - start)
  for i in start..<chunk.length() {
    out.push(chunk[i])
  }
  out
}

///|
/// Active `@Layer.Context` scoped to the current `Stream`, `Channel`, or `Sink`
/// execution (empty outside any `provide*` / `update*` boundary).
let current_context : Ref[@Layer.Context] = { val: @Layer.Context::empty(), }

///|
fn active_context() -> @Layer.Context {
  current_context.val
}

///|
async fn[T] with_context(ctx : @Layer.Context, body : async () -> T) -> T {
  let prev = current_context.val
  current_context.val = ctx
  defer {
    current_context.val = prev
  }
  body()
}

///|
async fn[T] with_context_noraise(
  ctx : @Layer.Context,
  body : async () -> T noraise,
) -> T noraise {
  let prev = current_context.val
  current_context.val = ctx
  defer {
    current_context.val = prev
  }
  body()
}
