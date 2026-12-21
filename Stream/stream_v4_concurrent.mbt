/// - **Overlay**: raii-async — Effect v4 parity concurrent `Stream` operators: halt-strategy merges, `switch_map`, `zip_latest_all`, `race_all`, `tap_sink`, `group_by`, plus `peel` / `combine`.

///|
/// Termination policy of a two-sided merge.
#derive(Eq, @debug.Debug)
pub(all) enum HaltStrategy {
  /// End as soon as the left stream ends.
  Left
  /// End as soon as the right stream ends.
  Right
  /// End when both streams have ended (default).
  Both
  /// End as soon as either stream ends.
  Either
}

///|
pub impl Show for HaltStrategy with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend HaltStrategy with Show::{output, to_string}

///|
priv enum MergeSide[A] {
  Elem(A)
  LeftEnd
  RightEnd
}

///|
/// Merge two streams, ending according to `strategy`. The side that is still
/// running when the merge ends is interrupted and finalized before `End` is
/// reported; a failure on either side fails the merge.
fn[A, E] merge_with_strategy(
  left : Stream[A, E],
  right : Stream[A, E],
  strategy : HaltStrategy,
  buffer_size : Int32,
) -> Stream[A, E] {
  let l : Stream[MergeSide[A], E] = left
    .map(a => MergeSide::Elem(a))
    .concat(Stream::succeed(LeftEnd))
  let r : Stream[MergeSide[A], E] = right
    .map(a => MergeSide::Elem(a))
    .concat(Stream::succeed(RightEnd))
  Stream::merge_all([l, r][:], buffer_size~).transform_chunks(chunk => {
    let out : Array[A] = []
    for m in chunk {
      match m {
        Elem(a) => out.push(a)
        LeftEnd => if strategy is (Left | Either) { return Ok((out, false)) }
        RightEnd => if strategy is (Right | Either) { return Ok((out, false)) }
      }
    }
    Ok((out, true))
  })
}

///|
/// Concurrently merge `self` and `other`, terminating according to
/// `halt_strategy`: `Both` (default) waits for both sides, `Left` / `Right`
/// ends when that side ends, `Either` ends as soon as either side ends. Any
/// side still running when the merge ends is interrupted and finalized.
pub fn[A, E] Stream::merge_halt(
  self : Stream[A, E],
  other : Stream[A, E],
  halt_strategy~ : HaltStrategy = Both,
  buffer_size~ : Int32 = 16,
) -> Stream[A, E] {
  if halt_strategy is Both {
    Stream::merge_all([self, other][:], buffer_size~)
  } else {
    merge_with_strategy(self, other, halt_strategy, buffer_size)
  }
}

///|
/// Merge `self` with `other`, emitting only the elements of `self`. `other`
/// runs in the background for its effects: it is interrupted when `self` ends,
/// and its failure fails the merged stream.
#alias(drain_fork)
pub fn[A, B, E] Stream::merge_left(
  self : Stream[A, E],
  other : Stream[B, E],
  buffer_size~ : Int32 = 16,
) -> Stream[A, E] {
  merge_with_strategy(self, other.drain(), Left, buffer_size)
}

///|
/// Merge `self` with `other`, emitting only the elements of `other`. `self`
/// runs in the background for its effects: it is interrupted when `other` ends,
/// and its failure fails the merged stream.
pub fn[A, B, E] Stream::merge_right(
  self : Stream[A, E],
  other : Stream[B, E],
  buffer_size~ : Int32 = 16,
) -> Stream[B, E] {
  merge_with_strategy(self.drain(), other, Right, buffer_size)
}

///|
/// Merge two streams of different element types: elements of `self` arrive as
/// `Ok` and elements of `other` as `Err`.
pub fn[A, B, E] Stream::merge_result(
  self : Stream[A, E],
  other : Stream[B, E],
  buffer_size~ : Int32 = 16,
) -> Stream[Result[A, B], E] {
  let l : Stream[Result[A, B], E] = self.map(a => Ok(a))
  let r : Stream[Result[A, B], E] = other.map(b => Err(b))
  Stream::merge_all([l, r][:], buffer_size~)
}

///|
/// Run `effect` concurrently with the stream. The effect is interrupted when
/// the stream ends first; if the effect fails, the stream fails.
pub fn[A, B, E] Stream::merge_async(
  self : Stream[A, E],
  effect : async () -> @Concurrent.Outcome[B, E],
) -> Stream[A, E] {
  merge_with_strategy(self, Stream::from_async_drain(effect), Left, 16)
}

///|
/// Map each element to an inner stream, keeping only the `max_concurrency`
/// most recent inner streams alive: when a new element arrives and the limit is
/// reached, the oldest inner stream is interrupted and fully finalized before
/// the new one starts. Outputs are merged through a buffer of `buffer_size`
/// chunks. An inner or outer failure fails the result.
pub fn[A, B, E] Stream::switch_map(
  self : Stream[A, E],
  f : (A) -> Stream[B, E],
  max_concurrency~ : Int32 = 1,
  buffer_size~ : Int32 = 16,
) -> Stream[B, E] {
  let limit = clamp_positive(max_concurrency)
  let cap = clamp_positive(buffer_size)
  Stream::from_pull((scope, group) => {
    let out_q : @aqueue.Queue[MergeMsg[B, E]] = @aqueue.Queue(
      kind=Blocking(cap),
    )
    let active : Array[(Int32, @async.Task[Unit], Ref[Bool])] = []
    let next_inner_id : Ref[Int32] = { val: 0, }
    let failed : Ref[@Concurrent.Cause[E]?] = { val: None, }
    let outer_task_ref : Ref[@async.Task[Unit]?] = { val: None, }
    let prune_active = fn() {
      let mut i = 0
      while i < active.length() {
        if active[i].2.val {
          ignore(active.remove(i))
        } else {
          i = i + 1
        }
      }
    }
    let active_tasks = fn() -> Array[@async.Task[Unit]] {
      let out : Array[@async.Task[Unit]] = []
      for entry in active {
        out.push(entry.1)
      }
      out
    }
    let driver = group.spawn(no_wait=true, allow_failure=true, () => {
      let outer_cause : Ref[@Concurrent.Cause[E]?] = { val: None, }
      let ot = group.spawn(no_wait=true, allow_failure=true, () => {
        outer_cause.val = drive_stream(self, "Stream::switch_map", chunk => {
          for a in chunk {
            if failed.val is Some(_) {
              return false
            }
            prune_active()
            while active.length() >= limit {
              let (_, oldest, _) = active.remove(0)
              oldest.cancel()
              join_quietly(oldest)
              prune_active()
            }
            if failed.val is Some(_) {
              return false
            }
            let inner = f(a)
            let my_id = next_inner_id.val
            next_inner_id.val = my_id + 1
            let done_flag : Ref[Bool] = { val: false, }
            let inner_task = group.spawn(no_wait=true, allow_failure=true, () => {
              defer {
                done_flag.val = true
              }
              match
                drive_stream(inner, "Stream::switch_map inner", c => {
                  if failed.val is Some(_) {
                    false
                  } else {
                    put_quietly(out_q, MergeMsg::Chunk(c))
                  }
                }) {
                Some(cause) if !cause.is_interrupted_only() =>
                  if failed.val is None {
                    failed.val = Some(cause)
                    match outer_task_ref.val {
                      Some(t) => t.cancel()
                      None => ()
                    }
                    for entry in active {
                      if entry.0 != my_id && !entry.2.val {
                        entry.1.cancel()
                      }
                    }
                  }
                _ => ()
              }
            })
            active.push((my_id, inner_task, done_flag))
          }
          failed.val is None
        })
      })
      outer_task_ref.val = Some(ot)
      if !await_task(ot) {
        ot.cancel()
        join_quietly(ot)
        cancel_and_join(active_tasks())
        return
      }
      match failed.val {
        Some(cause) => {
          cancel_and_join(active_tasks())
          ignore(put_quietly(out_q, MergeMsg::ProducerHalt(cause)))
        }
        None =>
          match outer_cause.val {
            None => {
              // upstream is exhausted: let the surviving inner streams finish
              let mut completed = true
              let mut idx = 0
              while idx < active.length() {
                let (_, t, done_flag) = active[idx]
                idx = idx + 1
                if !done_flag.val {
                  if !await_task(t) {
                    completed = false
                    break
                  }
                }
                if failed.val is Some(_) {
                  break
                }
              }
              match failed.val {
                Some(cause) => {
                  cancel_and_join(active_tasks())
                  ignore(put_quietly(out_q, MergeMsg::ProducerHalt(cause)))
                }
                None => {
                  cancel_and_join(active_tasks())
                  if completed {
                    ignore(put_quietly(out_q, MergeMsg::ProducerDone))
                  }
                }
              }
            }
            Some(cause) => {
              cancel_and_join(active_tasks())
              if !cause.is_interrupted_only() {
                ignore(put_quietly(out_q, MergeMsg::ProducerHalt(cause)))
              }
            }
          }
      }
    })
    ignore(
      scope.add_finalizer_or_run("Stream::switch_map", _exit => {
        out_q.close(clear=true)
        match outer_task_ref.val {
          Some(t) => t.cancel()
          None => ()
        }
        driver.cancel()
        join_quietly(driver)
        match outer_task_ref.val {
          Some(t) => join_quietly(t)
          None => ()
        }
        cancel_and_join(active_tasks())
        Ok(())
      }),
    )
    merge_queue_pull(out_q, "Stream::switch_map")
  })
}

///|
/// Combine the latest element of every stream into an array, emitting whenever
/// any stream produces once all of them have produced at least one element.
/// Ends when all streams have ended; fails when any of them fails.
pub fn[A, E] Stream::zip_latest_all(
  streams : ArrayView[Stream[A, E]],
  buffer_size~ : Int32 = 16,
) -> Stream[Array[A], E] {
  let n = streams.length()
  if n == 0 {
    return Stream::empty()
  }
  let tagged : Array[Stream[(Int32, A), E]] = []
  for i, s in streams {
    tagged.push(s.map(a => (i, a)))
  }
  Stream::suspend(() => {
    let latest : Array[A?] = Array::make(n, None)
    let missing : Ref[Int32] = { val: n, }
    Stream::merge_all(tagged[:], buffer_size~).transform_chunks(chunk => {
      let out : Array[Array[A]] = []
      for pair in chunk {
        let (i, a) = pair
        if latest[i] is None {
          missing.val = missing.val - 1
        }
        latest[i] = Some(a)
        if missing.val == 0 {
          let snapshot : Array[A] = Array(capacity=n)
          for slot in latest {
            if slot is Some(v) {
              snapshot.push(v)
            }
          }
          out.push(snapshot)
        }
      }
      Ok((out, true))
    })
  })
}

///|
/// Race any number of streams: the first to emit wins and the others are
/// interrupted and finalized.
pub fn[A, E] Stream::race_all(
  streams : ArrayView[Stream[A, E]],
) -> Stream[A, E] {
  if streams.is_empty() {
    return Stream::empty()
  }
  let mut acc = streams[0]
  for i in 1..<streams.length() {
    acc = acc.race(streams[i])
  }
  acc
}

///|
/// Feed every chunk of the stream to `sink` (running concurrently) before
/// passing it downstream. If the sink finishes early the stream simply
/// continues; if the sink fails the stream fails; when the stream ends it waits
/// for the sink to finish. The hand-off is a one-chunk rendezvous buffer, so the
/// sink applies back-pressure to the stream.
pub fn[A, E, Out] Stream::tap_sink(
  self : Stream[A, E],
  sink : Sink[Out, A, E],
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let sink_scope = match scope.fork() {
      Ok(s) => s
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let q : @State.Queue[Array[A], E] = @State.Queue::bounded(1)
    let sink_cause : Ref[@Concurrent.Cause[E]?] = { val: None, }
    let sink_done : Ref[Bool] = { val: false, }
    let task = group.spawn(no_wait=true, allow_failure=true, () => {
      let pull : Pull[A, E] = Pull::new(() => {
        match q.take() {
          Value(chunk) => Emit(chunk)
          Done => End
          Failed(cause) => Halt(cause)
          Interrupted(reason) => Halt(@Concurrent.Cause::interrupt(reason))
        }
      })
      let raw = run_guarded("Stream::tap_sink", () => {
        sink.run_discard_leftover(pull, sink_scope)
      })
      let cleanup = sink_scope.close_sequential(raw.exit_status(), 5000)
      let out = raw.attach_cleanup_failures(
        cleanup[:],
        location="Stream::tap_sink",
      )
      if !out.is_success() {
        sink_cause.val = Some(out.to_cause())
      }
      sink_done.val = true
      ignore(q.shutdown())
    })
    ignore(
      scope.add_finalizer_or_run("Stream::tap_sink", _exit => {
        ignore(q.shutdown())
        task.cancel()
        join_quietly(task)
        Ok(())
      }),
    )
    let up = self.to_pull(scope, group)
    latched_pull(() => {
      match up.next() {
        Emit(chunk) => {
          if !sink_done.val {
            let offered = q.offer(chunk)
            if !offered && @async.is_being_cancelled() {
              return Halt(
                @Concurrent.Cause::interrupt(
                  UserRequested("Stream::tap_sink cancelled"),
                ),
              )
            }
          }
          match sink_cause.val {
            Some(cause) => Halt(cause)
            None => Emit(chunk)
          }
        }
        End => {
          if !sink_done.val {
            ignore(q.end())
            if !await_task(task) {
              return Halt(
                @Concurrent.Cause::interrupt(
                  UserRequested("Stream::tap_sink cancelled"),
                ),
              )
            }
          }
          match sink_cause.val {
            Some(cause) => Halt(cause)
            None => End
          }
        }
        Halt(cause) => {
          ignore(q.fail_cause(cause))
          Halt(cause)
        }
      }
    })
  })
}

///|
/// Run `sink` on the beginning of the stream and return its result together
/// with a stream of everything the sink did not consume (its leftover followed
/// by the rest of upstream). The stream is opened in `scope` / `group`, which
/// own its resources; the returned remainder shares that opened cursor and can
/// therefore be consumed only once.
pub async fn[A, E, Out] Stream::peel(
  self : Stream[A, E],
  sink : Sink[Out, A, E],
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
) -> @Concurrent.Outcome[(Out, Stream[A, E]), E] noraise {
  let feed = ElemFeed::new(self.to_pull(scope, group))
  let sink_scope = match scope.fork() {
    Ok(s) => s
    Err(msg) => return @Concurrent.Outcome::Interrupted(UserRequested(msg))
  }
  let out = run_guarded("Stream::peel", () => {
    (sink.consume_fn)(feed.pull(), sink_scope)
  })
  let cleanup = sink_scope.close_sequential(out.exit_status(), 5000)
  match out {
    Success((value, sink_leftover)) => {
      feed.prepend_leftover(sink_leftover)
      let leftover = feed.leftover()
      let upstream_over = feed.ended
      let consumed : Ref[Bool] = { val: false, }
      let rest : Stream[A, E] = Stream::from_pull((_scope, _group) => {
        if consumed.val {
          return Pull::halt(
            @Concurrent.Cause::die({
              message: "the remainder returned by Stream::peel can only be consumed once",
              location: "Stream::peel",
            }),
          )
        }
        consumed.val = true
        let first : Ref[Bool] = { val: true, }
        latched_pull(() => {
          if first.val {
            first.val = false
            if !leftover.is_empty() {
              return Emit(leftover)
            }
          }
          if upstream_over {
            End
          } else {
            feed.up.next()
          }
        })
      })
      let ok : @Concurrent.Outcome[(Out, Stream[A, E]), E] = @Concurrent.Outcome::Success(
        (value, rest),
      )
      ok.attach_cleanup_failures(cleanup[:], location="Stream::peel")
    }
    other => {
      let failed : @Concurrent.Outcome[(Out, Stream[A, E]), E] = @Concurrent.Outcome::from_cause(
        other.to_cause(),
      )
      failed.attach_cleanup_failures(cleanup[:], location="Stream::peel")
    }
  }
}

///|
/// Combine two streams with full control over when each side is pulled.
/// `f(state, pull_left, pull_right)` pulls single elements from either side and
/// returns `Some((output, next_state))` to emit, or `None` to end the stream.
/// Both sides are closed as soon as the combined stream ends or fails.
pub fn[A, B, C, S, E] Stream::combine(
  self : Stream[A, E],
  other : Stream[B, E],
  initial : S,
  f : async (S, Pull[A, E], Pull[B, E]) -> @Concurrent.Outcome[(C, S)?, E],
) -> Stream[C, E] {
  Stream::from_pull((scope, group) => {
    let left : SubPull[A, E] = match SubPull::open(self, scope, group) {
      Ok(s) => s
      Err(cause) => return Pull::halt(cause)
    }
    let right : SubPull[B, E] = match SubPull::open(other, scope, group) {
      Ok(s) => s
      Err(cause) => {
        left.close(cause_to_exit_status(cause))
        return Pull::halt(cause)
      }
    }
    let left_feed = ElemFeed::new(Pull::new(() => left.next()))
    let right_feed = ElemFeed::new(Pull::new(() => right.next()))
    let pull_left = left_feed.pull()
    let pull_right = right_feed.pull()
    let state : Ref[S] = { val: initial, }
    latched_pull(() => {
      match
        run_guarded("Stream::combine", () => f(state.val, pull_left, pull_right)) {
        Success(Some((out, next))) => {
          state.val = next
          Emit([out])
        }
        Success(None) => {
          left.close(Succeeded)
          right.close(Succeeded)
          End
        }
        other => {
          let cause = other.to_cause()
          left.close(cause_to_exit_status(cause))
          right.close(cause_to_exit_status(cause))
          Halt(cause)
        }
      }
    })
  })
}

///|
priv struct GroupEntry[V, E] {
  q : @State.Queue[V, E]
  mut delivered : Bool
  mut opened : Bool
  mut closed : Bool
  mut unopened_full : Bool
}

///|
/// Split the stream into keyed substreams. `f` assigns each element a key and
/// a value; the first time a key is seen, `(key, substream)` is emitted, and
/// every value for that key is delivered through its substream (buffered up to
/// `buffer_size` values, then back-pressuring active substreams). Filtered or
/// unopened substreams drop overflow beyond `buffer_size` instead of deadlocking
/// sibling groups, and active downstream substreams finish draining buffered
/// items on clean completion.
pub fn[A, K : Eq + Hash, V, E] Stream::group_by(
  self : Stream[A, E],
  f : async (A) -> @Concurrent.Outcome[(K, V), E],
  buffer_size~ : Int32 = 16,
) -> Stream[(K, Stream[V, E]), E] {
  let cap = clamp_positive(buffer_size)
  Stream::from_pull((scope, group) => {
    let out_q : @aqueue.Queue[MergeMsg[(K, Stream[V, E]), E]] = @aqueue.Queue(
      kind=Blocking(cap),
    )
    let queues : Map[K, GroupEntry[V, E]] = Map([])
    let driver_failed : Ref[Bool] = { val: false, }
    let driver = group.spawn(no_wait=true, allow_failure=true, () => {
      let failure : Ref[@Concurrent.Cause[E]?] = { val: None, }
      let outer = drive_stream(self, "Stream::group_by", chunk => {
        for a in chunk {
          match run_guarded("Stream::group_by", () => f(a)) {
            Success((key, value)) =>
              match queues.get(key) {
                None => {
                  let q : @State.Queue[V, E] = @State.Queue::bounded(cap)
                  let entry : GroupEntry[V, E] = {
                    q,
                    delivered: false,
                    opened: false,
                    closed: false,
                    unopened_full: false,
                  }
                  queues[key] = entry
                  let sub : Stream[V, E] = Stream::from_pull((
                    sub_scope,
                    sub_group,
                  ) => {
                    entry.opened = true
                    entry.unopened_full = false
                    ignore(
                      sub_scope.add_finalizer_or_run(
                        "Stream::group_by substream",
                        _exit => {
                          // detach an abandoned substream so it cannot stall its siblings
                          entry.closed = true
                          ignore(q.shutdown())
                          Ok(())
                        },
                      ),
                    )
                    Stream::from_queue(q.as_dequeue()).to_pull(
                      sub_scope, sub_group,
                    )
                  })
                  if !put_quietly(out_q, MergeMsg::Chunk([(key, sub)])) {
                    return false
                  }
                  ignore(q.try_offer(value))
                }
                Some(entry) =>
                  if entry.closed {
                    ()
                  } else if entry.opened {
                    let offered = entry.q.offer(value)
                    if !offered && @async.is_being_cancelled() {
                      return false
                    }
                  } else if entry.q.try_offer(value) {
                    ()
                  } else if !entry.unopened_full {
                    let mut placed = false
                    for _ in 0..<8 {
                      if @async.is_being_cancelled() {
                        return false
                      }
                      let paused = @async.handle_cancellation(() => {
                        @async.pause()
                      }) catch {
                        _ => None
                      }
                      if paused is None {
                        return false
                      }
                      if entry.closed {
                        placed = true
                        break
                      }
                      if entry.opened {
                        let offered = entry.q.offer(value)
                        if !offered && @async.is_being_cancelled() {
                          return false
                        }
                        placed = true
                        break
                      }
                      if entry.q.try_offer(value) {
                        placed = true
                        break
                      }
                    }
                    if !placed && entry.delivered && !entry.opened {
                      entry.unopened_full = true
                    }
                  }
              }
            other => {
              failure.val = Some(other.to_cause())
              return false
            }
          }
        }
        !@async.is_being_cancelled()
      })
      let halt = match failure.val {
        Some(cause) => Some(cause)
        None => outer
      }
      match halt {
        None => {
          for _k, entry in queues {
            ignore(entry.q.end())
          }
          ignore(put_quietly(out_q, MergeMsg::ProducerDone))
        }
        Some(cause) => {
          driver_failed.val = true
          for _k, entry in queues {
            ignore(entry.q.fail_cause(cause))
          }
          ignore(put_quietly(out_q, MergeMsg::ProducerHalt(cause)))
        }
      }
    })
    ignore(
      scope.add_finalizer_or_run("Stream::group_by", exit => {
        out_q.close(clear=true)
        driver.cancel()
        join_quietly(driver)
        for _k, entry in queues {
          match exit {
            Succeeded =>
              if entry.delivered || (entry.opened && !entry.closed) {
                ignore(entry.q.end())
              } else {
                ignore(entry.q.shutdown())
              }
            Interrupted(_) => ignore(entry.q.shutdown())
            Failed(_) | Defected(_) =>
              if !driver_failed.val {
                ignore(entry.q.shutdown())
              }
          }
        }
        Ok(())
      }),
    )
    let raw = merge_queue_pull(out_q, "Stream::group_by")
    latched_pull(() => {
      match raw.next() {
        Emit(chunk) => {
          for pair in chunk {
            match queues.get(pair.0) {
              Some(entry) => entry.delivered = true
              None => ()
            }
          }
          Emit(chunk)
        }
        step => step
      }
    })
  })
}

///|
/// Run the stream and add up its elements, starting from `A::default()`.
pub async fn[A : Add + Default, E] Stream::run_sum(
  self : Stream[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  self.run_fold(Default::default(), (acc, x) => acc + x)
}

///|
/// Run the stream, folding with an effectful step. A failing step stops the run.
pub async fn[A, E, Out] Stream::run_fold_async(
  self : Stream[A, E],
  initial : Out,
  f : async (Out, A) -> @Concurrent.Outcome[Out, E],
) -> @Concurrent.Outcome[Out, E] noraise {
  self.run(Sink::fold_async(initial, f))
}

///|
/// Run the stream, calling `f` on each element until it returns `false`; the
/// rest of the stream is not pulled.
pub async fn[A, E] Stream::run_for_each_while(
  self : Stream[A, E],
  f : async (A) -> @Concurrent.Outcome[Bool, E],
) -> @Concurrent.Outcome[Unit, E] noraise {
  self.run(Sink::for_each_while(f))
}

///|
/// Run the stream, calling `f` once per upstream chunk.
pub async fn[A, E] Stream::run_for_each_array(
  self : Stream[A, E],
  f : async (ArrayView[A]) -> @Concurrent.Outcome[Unit, E],
) -> @Concurrent.Outcome[Unit, E] noraise {
  self.run(Sink::for_each_chunk(f))
}

///|
/// Run a stream of strings and concatenate everything it emits.
pub async fn[E] Stream::mk_string(
  self : Stream[String, E],
) -> @Concurrent.Outcome[String, E] noraise {
  self.run(Sink::mk_string(""))
}

///|
/// Run a stream of byte chunks and concatenate everything it emits.
pub async fn[E] Stream::mk_bytes(
  self : Stream[Bytes, E],
) -> @Concurrent.Outcome[Bytes, E] noraise {
  let buf = Buffer()
  self
  .run_fold((), (_acc, chunk) => buf.write_bytesview(chunk))
  .map(_ => buf.to_bytes())
}

///|
/// Combine two streams chunk-by-chunk with full control over when each side is
/// pulled. `f(state, pull_left, pull_right)` pulls raw chunks from either side
/// and returns `Some((output_chunk, next_state))` to emit, or `None` to end.
/// Both sides are closed as soon as the combined stream ends or fails.
pub fn[A, B, C, S, E] Stream::combine_array(
  self : Stream[A, E],
  other : Stream[B, E],
  initial : S,
  f : async (S, Pull[A, E], Pull[B, E]) -> @Concurrent.Outcome[
    (Array[C], S)?,
    E,
  ],
) -> Stream[C, E] {
  Stream::from_pull((scope, group) => {
    let left : SubPull[A, E] = match SubPull::open(self, scope, group) {
      Ok(s) => s
      Err(cause) => return Pull::halt(cause)
    }
    let right : SubPull[B, E] = match SubPull::open(other, scope, group) {
      Ok(s) => s
      Err(cause) => {
        left.close(cause_to_exit_status(cause))
        return Pull::halt(cause)
      }
    }
    let pull_left = Pull::new(() => left.next())
    let pull_right = Pull::new(() => right.next())
    let state : Ref[S] = { val: initial, }
    latched_pull(() => {
      for ;; {
        match
          run_guarded("Stream::combine_array", () => {
            f(state.val, pull_left, pull_right)
          }) {
          Success(Some((out, next))) => {
            state.val = next
            if !out.is_empty() {
              return Emit(out)
            }
          }
          Success(None) => {
            left.close(Succeeded)
            right.close(Succeeded)
            return End
          }
          other => {
            let cause = other.to_cause()
            left.close(cause_to_exit_status(cause))
            right.close(cause_to_exit_status(cause))
            return Halt(cause)
          }
        }
      }
    })
  })
}

///|
/// Zip two streams at the chunk level by calling `f(left_chunk, right_chunk)`,
/// which returns `(emitted, leftover_left, leftover_right)`. Any non-empty
/// leftovers are carried into the next pull; ends when either side ends.
pub fn[A, B, C, E] Stream::zip_with_array(
  self : Stream[A, E],
  other : Stream[B, E],
  f : (ArrayView[A], ArrayView[B]) -> (Array[C], Array[A], Array[B]),
) -> Stream[C, E] {
  Stream::from_pull((scope, group) => {
    let left : SubPull[A, E] = match SubPull::open(self, scope, group) {
      Ok(s) => s
      Err(cause) => return Pull::halt(cause)
    }
    let right : SubPull[B, E] = match SubPull::open(other, scope, group) {
      Ok(s) => s
      Err(cause) => {
        left.close(cause_to_exit_status(cause))
        return Pull::halt(cause)
      }
    }
    let rem_l : Ref[Array[A]] = { val: [], }
    let rem_r : Ref[Array[B]] = { val: [], }
    latched_pull(() => {
      for ;; {
        let lc = if !rem_l.val.is_empty() {
          let c = rem_l.val
          rem_l.val = []
          c
        } else {
          match left.next() {
            Emit(c) => c
            End => {
              right.close(Succeeded)
              return End
            }
            Halt(cause) => {
              right.close(cause_to_exit_status(cause))
              return Halt(cause)
            }
          }
        }
        let rc = if !rem_r.val.is_empty() {
          let c = rem_r.val
          rem_r.val = []
          c
        } else {
          match right.next() {
            Emit(c) => c
            End => {
              left.close(Succeeded)
              return End
            }
            Halt(cause) => {
              left.close(cause_to_exit_status(cause))
              return Halt(cause)
            }
          }
        }
        let (out, nl, nr) = f(lc[:], rc[:])
        rem_l.val = nl
        rem_r.val = nr
        if !out.is_empty() {
          return Emit(out)
        }
      }
    })
  })
}

///|
/// Partition `self` by `pred` into two scoped `@State.Dequeue[A, E]` queues
/// `(matching, non_matching)` driven by a background producer bound to `scope`
/// and `group`. Closing `scope` cancels and finalizes the upstream stream.
pub async fn[A, E] Stream::partition_queue(
  self : Stream[A, E],
  pred : (A) -> Bool,
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
  buffer_size~ : Int32 = 16,
) -> (@State.Dequeue[A, E], @State.Dequeue[A, E]) noraise {
  let cap = clamp_positive(buffer_size)
  let q_true : @State.Queue[A, E] = @State.Queue::bounded(cap)
  let q_false : @State.Queue[A, E] = @State.Queue::bounded(cap)
  if scope.is_closed() {
    let cause : @Concurrent.Cause[E] = @Concurrent.Cause::die({
      message: "cannot partition_queue: async scope already closed",
      location: "Stream::partition_queue",
    })
    ignore(q_true.fail_cause(cause))
    ignore(q_false.fail_cause(cause))
    return (q_true.as_dequeue(), q_false.as_dequeue())
  }
  let driver = group.spawn(no_wait=true, allow_failure=true, () => {
    let res = drive_stream(self, "Stream::partition_queue", chunk => {
      for a in chunk {
        let target = if pred(a) { q_true } else { q_false }
        if !target.offer(a) && @async.is_being_cancelled() {
          return false
        }
      }
      !@async.is_being_cancelled()
    })
    match res {
      None => {
        ignore(q_true.end())
        ignore(q_false.end())
      }
      Some(cause) => {
        ignore(q_true.fail_cause(cause))
        ignore(q_false.fail_cause(cause))
      }
    }
  })
  ignore(
    scope.add_finalizer_or_run("Stream::partition_queue", _exit => {
      ignore(q_true.shutdown())
      ignore(q_false.shutdown())
      driver.cancel()
      join_quietly(driver)
      Ok(())
    }),
  )
  (q_true.as_dequeue(), q_false.as_dequeue())
}

///|
/// Return a multicast `Stream[A, E]` sharing a single lazily-started upstream
/// subscription across concurrent consumers within `scope` and `group`.
///
priv enum ShareState[E] {
  Inactive
  Running
  Ended
  Halted(@Concurrent.Cause[E])
}

///|
/// Share a single lazy upstream execution among multiple subscribers, owned by
/// `scope` and `group`.
///
/// Upstream starts when the first subscriber attaches, broadcasts chunks to all
/// active subscribers (optionally replaying the last `replay` elements to
/// subscribers that join while upstream is active or after upstream completes),
/// and is cancelled and finalized when the last active subscriber exits (after
/// `idle_time_to_live`, if configured) or when `scope` closes. A later subscriber
/// after idle reset while `scope` is open starts a fresh run.
pub async fn[A, E] Stream::share(
  self : Stream[A, E],
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
  buffer_size~ : Int32 = 16,
  replay~ : Int32 = 0,
  idle_time_to_live? : @Concurrent.Duration,
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> Stream[A, E] noraise {
  let cap = clamp_positive(buffer_size)
  let replay_cap = if replay < 0 { 0 } else { replay }
  let has_ttl = match idle_time_to_live {
    Some(ttl) => !ttl.is_zero()
    None => false
  }
  let next_id : Ref[Int32] = { val: 0, }
  let active_subs : Ref[Int32] = { val: 0, }
  let subs : Map[Int32, @aqueue.Queue[PullStep[A, E]]] = Map([])
  let history : Array[A] = []
  let state : Ref[ShareState[E]] = { val: Inactive, }
  let producer : Ref[@async.Task[Unit]?] = { val: None, }
  let ttl_task : Ref[@async.Task[Unit]?] = { val: None, }
  let ttl_gen : Ref[Int32] = { val: 0, }
  let epoch : Ref[Int32] = { val: 0, }
  let scope_closed : Ref[Bool] = { val: scope.is_closed(), }
  let cancel_ttl = fn() {
    ttl_gen.val = ttl_gen.val + 1
    match ttl_task.val {
      Some(t) => {
        ttl_task.val = None
        t.cancel()
      }
      None => ()
    }
  }
  let stop_producer = async fn() -> Unit noraise {
    match producer.val {
      Some(t) => {
        producer.val = None
        epoch.val = epoch.val + 1
        t.cancel()
        join_quietly(t)
      }
      None => ()
    }
  }
  let schedule_ttl = fn() {
    match idle_time_to_live {
      Some(ttl) if !ttl.is_zero() && !scope_closed.val => {
        cancel_ttl()
        let my_gen = ttl_gen.val
        let my_epoch = epoch.val
        ttl_task.val = Some(
          group.spawn(no_wait=true, allow_failure=true, () => {
            let slept = clock.sleep(ttl)
            if slept &&
              ttl_gen.val == my_gen &&
              epoch.val == my_epoch &&
              active_subs.val <= 0 &&
              !scope_closed.val {
              ttl_task.val = None
              stop_producer()
              state.val = Inactive
              history.clear()
            }
          }),
        )
      }
      _ => ()
    }
  }
  let on_idle = async fn() -> Unit noraise {
    if scope_closed.val || active_subs.val > 0 {
      return
    }
    match state.val {
      Running =>
        if has_ttl {
          schedule_ttl()
        } else {
          stop_producer()
          state.val = Inactive
          history.clear()
        }
      Ended | Halted(_) =>
        if has_ttl {
          schedule_ttl()
        } else if replay_cap == 0 {
          state.val = Inactive
          history.clear()
        }
      Inactive => ()
    }
  }
  let start_producer = fn() -> Unit {
    if producer.val is None && !scope_closed.val {
      epoch.val = epoch.val + 1
      let my_epoch = epoch.val
      state.val = Running
      history.clear()
      producer.val = Some(
        group.spawn(no_wait=true, allow_failure=true, () => {
          let res = drive_stream(self, "Stream::share", chunk => {
            if epoch.val != my_epoch {
              return false
            }
            if !has_ttl && subs.is_empty() {
              return false
            }
            if replay_cap > 0 {
              for x in chunk {
                history.push(x)
              }
              let excess = history.length() - replay_cap
              if excess > 0 {
                for _ in 0..<excess {
                  ignore(history.remove(0))
                }
              }
            }
            if subs.is_empty() {
              if has_ttl {
                let paused = @async.handle_cancellation(() => @async.pause()) catch {
                  _ => None
                }
                return paused is Some(_) && epoch.val == my_epoch
              }
              return false
            }
            let targets = subs.to_array()
            for pair in targets {
              let (id, q) = pair
              if subs.contains(id) {
                if !put_quietly(q, Emit(chunk)) {
                  if @async.is_being_cancelled() || epoch.val != my_epoch {
                    return false
                  }
                  subs.remove(id)
                }
              }
            }
            has_ttl || !subs.is_empty()
          })
          if epoch.val == my_epoch {
            producer.val = None
            let targets = subs.to_array()
            subs.clear()
            match res {
              None => {
                state.val = Ended
                for pair in targets {
                  ignore(put_quietly(pair.1, End))
                }
              }
              Some(cause) => {
                state.val = Halted(cause)
                for pair in targets {
                  ignore(put_quietly(pair.1, Halt(cause)))
                }
              }
            }
            if active_subs.val <= 0 && !scope_closed.val {
              if has_ttl {
                if ttl_task.val is None {
                  schedule_ttl()
                }
              } else if replay_cap == 0 {
                state.val = Inactive
                history.clear()
              }
            }
          }
        }),
      )
    }
  }
  if !scope_closed.val {
    ignore(
      scope.add_finalizer_or_run("Stream::share", _exit => {
        scope_closed.val = true
        let pending_ttl = ttl_task.val
        cancel_ttl()
        match pending_ttl {
          Some(t) => join_quietly(t)
          None => ()
        }
        for _id, q in subs {
          q.close(clear=true)
        }
        subs.clear()
        stop_producer()
        state.val = Inactive
        history.clear()
        Ok(())
      }),
    )
  }
  Stream::from_pull((sub_scope, _sub_group) => {
    if scope_closed.val || scope.is_closed() {
      return Pull::halt(
        @Concurrent.Cause::die({
          message: "cannot subscribe to Stream::share: async scope already closed",
          location: "Stream::share",
        }),
      )
    }
    cancel_ttl()
    active_subs.val = active_subs.val + 1
    match state.val {
      Ended | Halted(_) => {
        let replay_snap : Array[A] = if replay_cap > 0 && !history.is_empty() {
          history.copy()
        } else {
          []
        }
        let terminal : PullStep[A, E] = match state.val {
          Ended => End
          Halted(c) => Halt(c)
          _ => End
        }
        ignore(
          sub_scope.add_finalizer_or_run("Stream::share subscriber", _exit => {
            active_subs.val = active_subs.val - 1
            if active_subs.val <= 0 {
              on_idle()
            }
            Ok(())
          }),
        )
        let replay_sent : Ref[Bool] = { val: replay_snap.is_empty(), }
        latched_pull(() => {
          if !replay_sent.val {
            replay_sent.val = true
            return Emit(replay_snap)
          }
          terminal
        })
      }
      Running => {
        let id = next_id.val
        next_id.val = id + 1
        let q : @aqueue.Queue[PullStep[A, E]] = @aqueue.Queue(
          kind=Blocking(cap),
        )
        let replay_snap : Array[A] = if replay_cap > 0 && !history.is_empty() {
          history.copy()
        } else {
          []
        }
        subs[id] = q
        ignore(
          sub_scope.add_finalizer_or_run("Stream::share subscriber", _exit => {
            subs.remove(id)
            q.close(clear=true)
            active_subs.val = active_subs.val - 1
            if active_subs.val <= 0 {
              on_idle()
            }
            Ok(())
          }),
        )
        let replay_sent : Ref[Bool] = { val: replay_snap.is_empty(), }
        latched_pull(() => {
          if !replay_sent.val {
            replay_sent.val = true
            return Emit(replay_snap)
          }
          let mut step : PullStep[A, E]? = None
          let status = @async.handle_cancellation(() => step = Some(q.get())) catch {
            _ => Some(())
          }
          if status is None {
            return Halt(
              @Concurrent.Cause::interrupt(
                UserRequested("Stream::share subscriber cancelled"),
              ),
            )
          }
          match step {
            Some(s) => s
            None => End
          }
        })
      }
      Inactive => {
        let id = next_id.val
        next_id.val = id + 1
        let q : @aqueue.Queue[PullStep[A, E]] = @aqueue.Queue(
          kind=Blocking(cap),
        )
        subs[id] = q
        start_producer()
        ignore(
          sub_scope.add_finalizer_or_run("Stream::share subscriber", _exit => {
            subs.remove(id)
            q.close(clear=true)
            active_subs.val = active_subs.val - 1
            if active_subs.val <= 0 {
              on_idle()
            }
            Ok(())
          }),
        )
        latched_pull(() => {
          let mut step : PullStep[A, E]? = None
          let status = @async.handle_cancellation(() => step = Some(q.get())) catch {
            _ => Some(())
          }
          if status is None {
            return Halt(
              @Concurrent.Cause::interrupt(
                UserRequested("Stream::share subscriber cancelled"),
              ),
            )
          }
          match step {
            Some(s) => s
            None => End
          }
        })
      }
    }
  })
}
