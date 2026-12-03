/// - **Overlay**: raii-async — Effect v4 parity completions for `Pull`, `Stream` (`transform_pull_bracket`, `from_iterator_succeed`, `with_execution_plan`), and `Sink` (`from_transform`, `reduce*_array`, `take_while_filter*`, `catch_all`, `map_end`/`map_leftover`).

///|
/// Pull one step from `self` and dispatch to the matching async handler:
/// `on_success` for an emitted chunk, `on_done` on clean `End`, or
/// `on_failure` on `Halt(cause)`.
#alias(match_effect)
pub async fn[A, E, Out, E2] Pull::match_async(
  self : Pull[A, E],
  on_success~ : async (ArrayView[A]) -> @Concurrent.Outcome[Out, E2],
  on_failure~ : async (@Concurrent.Cause[E]) -> @Concurrent.Outcome[Out, E2],
  on_done~ : async () -> @Concurrent.Outcome[Out, E2],
) -> @Concurrent.Outcome[Out, E2] noraise {
  match self.next() {
    Emit(chunk) =>
      run_guarded("Pull::match_async(on_success)", () => on_success(chunk[:]))
    End => run_guarded("Pull::match_async(on_done)", on_done)
    Halt(cause) =>
      run_guarded("Pull::match_async(on_failure)", () => on_failure(cause))
  }
}

///|
/// Low-level bracketed transformation of the opened pull of this stream.
/// `f` receives the upstream pull, the parent `AsyncScope`, a forked child
/// `AsyncScope` that is closed deterministically as soon as the resulting pull
/// completes or halts, and the `TaskGroup`.
pub fn[A, E, B, E2] Stream::transform_pull_bracket(
  self : Stream[A, E],
  f : async (Pull[A, E], @Async.AsyncScope, @Async.AsyncScope, @async.TaskGroup) -> @Concurrent.Outcome[
    Pull[B, E2],
    E2,
  ],
) -> Stream[B, E2] {
  Stream::from_pull((scope, group) => {
    let forked = match scope.fork() {
      Ok(s) => s
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let up = self.to_pull(scope, group)
    match
      run_guarded("Stream::transform_pull_bracket", () => {
        f(up, scope, forked, group)
      }) {
      Success(inner) => {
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
        latched_pull(() => {
          match inner.next() {
            Emit(chunk) => Emit(chunk)
            End => {
              close_forked(Succeeded)
              End
            }
            Halt(cause) => {
              close_forked(cause_to_exit_status(cause))
              Halt(cause)
            }
          }
        })
      }
      other => {
        @async.protect_from_cancel(() => {
          ignore(forked.close_sequential(other.exit_status(), 5000))
        }) catch {
          _ => ()
        }
        Pull::halt(other.to_cause())
      }
    }
  })
}

///|
/// Construct a `Stream[A, E]` from an `Iter[A]`, batching elements into chunks
/// of at most `chunk_size` (Effect v4 `Stream.fromIteratorSucceed` parity).
pub fn[A, E] Stream::from_iterator_succeed(
  iter : Iter[A],
  chunk_size~ : Int32 = 64,
) -> Stream[A, E] {
  Stream::from_iter(iter, chunk_size~)
}

///|
/// Apply a `@Resilience.ExecutionPlan` fallback policy to `self`.
///
/// Runs `self` first inside a forked child scope. If `self` halts with a
/// recoverable typed failure (and either `prevent_fallback_on_partial_stream`
/// is `false` or no elements were emitted yet), closes the failed primary scope
/// and executes `plan` to obtain a fallback `Stream[A, E]`.
pub fn[A, E] Stream::with_execution_plan(
  self : Stream[A, E],
  plan : @Resilience.ExecutionPlan[Stream[A, E], E],
  prevent_fallback_on_partial_stream~ : Bool = false,
  on_event? : (@Resilience.PlanEvent[E]) -> Unit,
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let primary : SubPull[A, E] = match SubPull::open(self, scope, group) {
      Ok(s) => s
      Err(cause) => return Pull::halt(cause)
    }
    let emitted_any : Ref[Bool] = { val: false, }
    let fallback_sub : Ref[SubPull[A, E]?] = { val: None, }
    latched_pull(() => {
      for ;; {
        match fallback_sub.val {
          Some(fb) => return fb.next()
          None =>
            match primary.next() {
              Emit(chunk) =>
                if !chunk.is_empty() {
                  emitted_any.val = true
                  return Emit(chunk)
                }
              End => return End
              Halt(cause) => {
                if cause.has_interrupt() ||
                  cause.has_dies() ||
                  (prevent_fallback_on_partial_stream && emitted_any.val) ||
                  plan.step_count() <= 0 {
                  return Halt(cause)
                }
                let active_plan = match on_event {
                  Some(listener) => plan.on_event(listener)
                  None => plan
                }
                match active_plan.run() {
                  ExitSuccess(next_stream) =>
                    match SubPull::open(next_stream, scope, group) {
                      Ok(sub) => fallback_sub.val = Some(sub)
                      Err(open_cause) => return Halt(open_cause)
                    }
                  ExitFailure(plan_cause) =>
                    return Halt(cause.combine(plan_cause))
                }
              }
            }
        }
      }
    })
  })
}

///|
/// Construct a `Stream[A, E]` driven by an ordered list of `@Resilience.PlanStep`s,
/// retrying each step up to `max_attempts` (with `backoff_ms` and `while_error`
/// filtering) and falling back to the next step even when a stream fails mid-pull
/// (unless `prevent_fallback_on_partial_stream` is `true` and elements were emitted).
pub fn[A, E] Stream::from_execution_plan(
  steps : ArrayView[@Resilience.PlanStep[Stream[A, E], E]],
  prevent_fallback_on_partial_stream~ : Bool = false,
  on_event? : (@Resilience.PlanEvent[E]) -> Unit,
  clock? : @Async.AsyncClock,
) -> Stream[A, E] {
  let snapshot = steps.to_owned()
  Stream::from_pull((scope, group) => {
    if snapshot.is_empty() {
      return Pull::halt(
        @Concurrent.Cause::die({
          message: "Stream::from_execution_plan requires at least one step",
          location: "Stream::from_execution_plan",
        }),
      )
    }
    let step_idx : Ref[Int32] = { val: 0, }
    let attempt : Ref[Int32] = { val: 0, }
    let emitted_any : Ref[Bool] = { val: false, }
    let active : Ref[SubPull[A, E]?] = { val: None, }
    let combined_cause : Ref[@Concurrent.Cause[E]?] = { val: None, }
    let record_cause = fn(c : @Concurrent.Cause[E]) {
      match combined_cause.val {
        None => combined_cause.val = Some(c)
        Some(prev) => combined_cause.val = Some(prev.combine(c))
      }
    }
    let emit_ev = fn(ev : @Resilience.PlanEvent[E]) {
      match on_event {
        Some(f) => f(ev)
        None => ()
      }
    }
    latched_pull(() => {
      for ;; {
        match active.val {
          Some(sub) =>
            match sub.next() {
              Emit(chunk) =>
                if !chunk.is_empty() {
                  emitted_any.val = true
                  return Emit(chunk)
                }
              End => {
                let st = snapshot[step_idx.val]
                emit_ev(
                  AttemptSuccess(
                    step=st.name,
                    step_index=step_idx.val,
                    attempt=attempt.val,
                    duration_ms=0L,
                  ),
                )
                return End
              }
              Halt(cause) => {
                active.val = None
                let st = snapshot[step_idx.val]
                emit_ev(
                  AttemptFailure(
                    step=st.name,
                    step_index=step_idx.val,
                    attempt=attempt.val,
                    duration_ms=0L,
                    cause~,
                  ),
                )
                record_cause(cause)
                if cause.has_interrupt() ||
                  cause.has_dies() ||
                  (prevent_fallback_on_partial_stream && emitted_any.val) {
                  return Halt(
                    match combined_cause.val {
                      Some(c) => c
                      None => cause
                    },
                  )
                }
                let retryable = match cause.find_fail() {
                  Some(e) => (st.while_error)(e)
                  None => false
                }
                let max_att = if st.max_attempts < 1 {
                  1
                } else {
                  st.max_attempts
                }
                if retryable && attempt.val < max_att {
                  if st.backoff_ms > 0L {
                    match clock {
                      Some(clk) =>
                        ignore(
                          clk.sleep(@Concurrent.Duration::millis(st.backoff_ms)),
                        )
                      None =>
                        ignore(
                          @async.handle_cancellation(() => {
                            @async.sleep(st.backoff_ms.to_int())
                          }) catch {
                            _ => None
                          },
                        )
                    }
                  }
                } else {
                  step_idx.val = step_idx.val + 1
                  attempt.val = 0
                }
              }
            }
          None => {
            if step_idx.val >= snapshot.length() {
              return Halt(
                match combined_cause.val {
                  Some(c) => c
                  None =>
                    @Concurrent.Cause::die({
                      message: "Stream::from_execution_plan exhausted",
                      location: "Stream::from_execution_plan",
                    })
                },
              )
            }
            let st = snapshot[step_idx.val]
            attempt.val = attempt.val + 1
            emit_ev(
              AttemptStart(
                step=st.name,
                step_index=step_idx.val,
                attempt=attempt.val,
              ),
            )
            match
              run_guarded("Stream::from_execution_plan(\{st.name})", st.action) {
              Success(stream) =>
                match SubPull::open(stream, scope, group) {
                  Ok(sub) => active.val = Some(sub)
                  Err(cause) => return Halt(cause)
                }
              other => {
                let cause = other.to_cause()
                emit_ev(
                  AttemptFailure(
                    step=st.name,
                    step_index=step_idx.val,
                    attempt=attempt.val,
                    duration_ms=0L,
                    cause~,
                  ),
                )
                record_cause(cause)
                if cause.has_interrupt() || cause.has_dies() {
                  return Halt(
                    match combined_cause.val {
                      Some(c) => c
                      None => cause
                    },
                  )
                }
                let retryable = match cause.find_fail() {
                  Some(e) => (st.while_error)(e)
                  None => false
                }
                let max_att = if st.max_attempts < 1 {
                  1
                } else {
                  st.max_attempts
                }
                if retryable && attempt.val < max_att {
                  if st.backoff_ms > 0L {
                    match clock {
                      Some(clk) =>
                        ignore(
                          clk.sleep(@Concurrent.Duration::millis(st.backoff_ms)),
                        )
                      None =>
                        ignore(
                          @async.handle_cancellation(() => {
                            @async.sleep(st.backoff_ms.to_int())
                          }) catch {
                            _ => None
                          },
                        )
                    }
                  }
                } else {
                  step_idx.val = step_idx.val + 1
                  attempt.val = 0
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
/// Construct a `Sink[Out, In, E]` from a pull-transforming async function
/// returning `(Out, Array[In])` (result plus optional unconsumed leftovers).
pub fn[Out, In, E] Sink::from_transform(
  transform : async (Pull[In, E], @Async.AsyncScope) -> @Concurrent.Outcome[
    (Out, Array[In]),
    E,
  ],
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, scope) => {
    run_guarded("Sink::from_transform", () => transform(pull, scope))
  })
}

///|
/// Construct a `Sink[Out, In, E]` that ignores upstream input and completes with
/// the result value produced by `effect` (discarding any returned leftovers).
#alias(from_effect_end)
pub fn[Out, In, L, E] Sink::from_async_end(
  effect : async () -> @Concurrent.Outcome[(Out, Array[L]), E],
) -> Sink[Out, In, E] {
  Sink::new((_pull, _scope) => {
    match run_guarded("Sink::from_async_end", effect) {
      Success((out, _leftover)) => @Concurrent.Outcome::Success(out)
      other => @Concurrent.Outcome::from_cause(other.to_cause())
    }
  })
}

///|
/// Return a `Sink` identical to `self` that ignores any unconsumed leftovers.
pub fn[Out, In, E] Sink::ignore_leftover(
  self : Sink[Out, In, E],
) -> Sink[Out, In, E] {
  sink_with_leftover((pull, scope) => {
    (self.consume_fn)(pull, scope).map(pair => (pair.0, []))
  })
}

///|
/// Transform the terminal output (and any leftover view) of `self` via `f`.
pub fn[Out, Out2, In, E] Sink::map_end(
  self : Sink[Out, In, E],
  f : (Out, ArrayView[In]) -> Out2,
) -> Sink[Out2, In, E] {
  sink_with_leftover((pull, scope) => {
    (self.consume_fn)(pull, scope).map(pair => (f(pair.0, pair.1[:]), pair.1))
  })
}

///|
/// Effectfully transform the terminal output (and any leftover view) of
/// `self` via `f`.
#alias(map_effect_end)
pub fn[Out, Out2, In, E] Sink::map_async_end(
  self : Sink[Out, In, E],
  f : async (Out, ArrayView[In]) -> @Concurrent.Outcome[Out2, E],
) -> Sink[Out2, In, E] {
  sink_with_leftover((pull, scope) => {
    match (self.consume_fn)(pull, scope) {
      Success((out, leftover)) =>
        run_guarded("Sink::map_async_end", () => f(out, leftover[:])).map(v => {
          (v, leftover)
        })
      other => @Concurrent.Outcome::from_cause(other.to_cause())
    }
  })
}

///|
/// Transform the leftover array elements produced by a leftover-carrying `Sink`.
pub fn[Out, In, L, L2, E] Sink::map_leftover(
  self : Sink[(Out, Array[L]), In, E],
  f : (L) -> L2,
) -> Sink[(Out, Array[L2]), In, E] {
  self.map(pair => {
    let (out, leftover) = pair
    let mapped : Array[L2] = Array(capacity=leftover.length())
    for x in leftover {
      mapped.push(f(x))
    }
    (out, mapped)
  })
}

///|
/// Reduce incoming non-empty chunks starting from `initial()` using `f` while
/// `cont(state)` returns `true`, stopping as soon as `cont(state)` becomes `false`.
pub fn[Out, In, E] Sink::reduce_while_array(
  initial : () -> Out,
  cont : (Out) -> Bool,
  f : (Out, ArrayView[In]) -> Out,
) -> Sink[Out, In, E] {
  Sink::new((pull, _scope) => {
    let mut state = initial()
    if !cont(state) {
      return @Concurrent.Outcome::Success(state)
    }
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          if !chunk.is_empty() {
            state = f(state, chunk[:])
            if !cont(state) {
              return @Concurrent.Outcome::Success(state)
            }
          }
        End => return @Concurrent.Outcome::Success(state)
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Effectfully reduce incoming non-empty chunks starting from `initial()` using
/// `f` while `cont(state)` returns `true`.
#alias(reduce_while_array_effect)
pub fn[Out, In, E] Sink::reduce_while_array_async(
  initial : () -> Out,
  cont : (Out) -> Bool,
  f : async (Out, ArrayView[In]) -> @Concurrent.Outcome[Out, E],
) -> Sink[Out, In, E] {
  Sink::new((pull, _scope) => {
    let mut state = initial()
    if !cont(state) {
      return @Concurrent.Outcome::Success(state)
    }
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          if !chunk.is_empty() {
            match
              run_guarded("Sink::reduce_while_array_async", () => {
                f(state, chunk[:])
              }) {
              Success(next_state) => {
                state = next_state
                if !cont(state) {
                  return @Concurrent.Outcome::Success(state)
                }
              }
              other => return @Concurrent.Outcome::from_cause(other.to_cause())
            }
          }
        End => return @Concurrent.Outcome::Success(state)
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Reduce all incoming non-empty chunks starting from `initial()` using `f`.
pub fn[Out, In, E] Sink::reduce_array(
  initial : () -> Out,
  f : (Out, ArrayView[In]) -> Out,
) -> Sink[Out, In, E] {
  Sink::new((pull, _scope) => {
    let mut state = initial()
    for ;; {
      match pull.next() {
        Emit(chunk) => if !chunk.is_empty() { state = f(state, chunk[:]) }
        End => return @Concurrent.Outcome::Success(state)
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Recover from typed failures `E` produced by this `Sink` by switching to
/// `recover(err)`, preserving defects and interruptions.
pub fn[Out, In, E, E2] Sink::catch_all(
  self : Sink[Out, In, E],
  recover : (E) -> Sink[Out, In, E2],
) -> Sink[Out, In, E2] {
  sink_with_leftover((pull, scope) => {
    let mapped_pull : Pull[In, E] = Pull::new(() => {
      match pull.next() {
        Emit(chunk) => Emit(chunk)
        End => End
        Halt(cause) =>
          match cause.find_die() {
            Some(d) => Halt(@Concurrent.Cause::die(d))
            None =>
              match cause.find_interrupt() {
                Some(r) => Halt(@Concurrent.Cause::interrupt(r))
                None => End
              }
          }
      }
    })
    match (self.consume_fn)(mapped_pull, scope) {
      Success(v) => @Concurrent.Outcome::Success(v)
      other =>
        match other.to_cause().find_error() {
          Ok(err) => {
            let fb = recover(err)
            (fb.consume_fn)(pull, scope)
          }
          Err(non_fail_cause) => @Concurrent.Outcome::from_cause(non_fail_cause)
        }
    }
  })
}

///|
/// Collect transformed elements while `filter(x)` returns `Some(out)` (Effect
/// `Sink.takeWhileFilter`). The first element mapped to `None` is consumed and
/// dropped; the rest of its chunk is leftover.
pub fn[In, Out, E] Sink::take_while_filter(
  filter : (In) -> Out?,
) -> Sink[Array[Out], In, E] {
  sink_with_leftover((pull, _scope) => {
    let out : Array[Out] = []
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            match filter(chunk[i]) {
              Some(v) => out.push(v)
              None =>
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
/// Effectfully collect transformed elements while `filter(x)` succeeds with
/// `Some(out)` (Effect `Sink.takeWhileFilterEffect`). The first element mapped to
/// `None` is consumed and dropped (the rest of its chunk is leftover); a failure
/// halts the sink.
#alias(take_while_filter_effect)
pub fn[In, Out, E] Sink::take_while_filter_async(
  filter : async (In) -> @Concurrent.Outcome[Out?, E],
) -> Sink[Array[Out], In, E] {
  sink_with_leftover((pull, _scope) => {
    let out : Array[Out] = []
    for ;; {
      match pull.next() {
        Emit(chunk) =>
          for i in 0..<chunk.length() {
            match
              run_guarded("Sink::take_while_filter_async", () => {
                filter(chunk[i])
              }) {
              Success(Some(v)) => out.push(v)
              Success(None) =>
                return @Concurrent.Outcome::Success(
                  (out, slice_from(chunk, i + 1)),
                )
              other => return @Concurrent.Outcome::from_cause(other.to_cause())
            }
          }
        End => return @Concurrent.Outcome::Success((out, []))
        Halt(cause) => return @Concurrent.Outcome::from_cause(cause)
      }
    }
  })
}

///|
/// Read the service bound to `tag` from the active `@Layer.Context` and emit it
/// as a single-element stream. Halts with a `Defect` if `tag` is not present.
pub fn[S, E] Stream::service(tag : @Layer.ServiceTag[S]) -> Stream[S, E] {
  Stream::from_pull((_scope, _group) => {
    match active_context().get(tag) {
      Some(svc) => {
        let emitted : Ref[Bool] = { val: false, }
        Pull::new(() => {
          if emitted.val {
            End
          } else {
            emitted.val = true
            Emit([svc])
          }
        })
      }
      None =>
        Pull::halt(
          @Concurrent.Cause::die({
            message: "missing service in Stream::service: " + tag.name(),
            location: "Stream::service",
          }),
        )
    }
  })
}

///|
/// Read the optional service bound to `tag` from the active `@Layer.Context`
/// and emit `Some(service)` when present or `None` when absent.
pub fn[S, E] Stream::service_option(
  tag : @Layer.ServiceTag[S],
) -> Stream[S?, E] {
  Stream::from_pull((_scope, _group) => {
    let found = active_context().get(tag)
    let emitted : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if emitted.val {
        End
      } else {
        emitted.val = true
        Emit([found])
      }
    })
  })
}

///|
/// Zip a stream of pairs `Stream[(A, B), E]` point-wise with `other`, flattening
/// each paired tuple into `(A, B, C)`. Terminates as soon as either stream ends.
pub fn[A, B, C, E] Stream::zip_flatten(
  self : Stream[(A, B), E],
  other : Stream[C, E],
) -> Stream[(A, B, C), E] {
  self.zip_with(other, (pair, c) => (pair.0, pair.1, c))
}

///|
/// Provide a `@Layer.Context` to this `Stream`, merging its services into the
/// active context during both opening and every subsequent pull step.
pub fn[A, E] Stream::provide_context(
  self : Stream[A, E],
  context : @Layer.Context,
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let merged = active_context().merge(context)
    let pull = with_context_noraise(merged, () => self.to_pull(scope, group))
    Pull::new(() => with_context_noraise(merged, () => pull.next()))
  })
}

///|
/// Provide a single typed service for `tag` to this `Stream`.
pub fn[S, A, E] Stream::provide_service(
  self : Stream[A, E],
  tag : @Layer.ServiceTag[S],
  service : S,
) -> Stream[A, E] {
  self.provide_context(@Layer.Context::make(tag, service))
}

///|
/// Evaluate `effect` when this `Stream` opens to construct a typed service for
/// `tag`, and provide that service to `self`. If `effect` fails, the stream
/// halts with its cause.
pub fn[S, A, E] Stream::provide_service_effect(
  self : Stream[A, E],
  tag : @Layer.ServiceTag[S],
  effect : async () -> @Concurrent.Outcome[S, E],
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let outer = active_context()
    match
      with_context_noraise(outer, () => {
        run_guarded("Stream::provide_service_effect", effect)
      }) {
      Success(svc) => {
        let merged = outer.add(tag, svc)
        let pull = with_context_noraise(merged, () => self.to_pull(scope, group))
        Pull::new(() => with_context_noraise(merged, () => pull.next()))
      }
      other => Pull::halt(other.to_cause())
    }
  })
}

///|
/// Build `layer` inside this `Stream`'s `@Async.AsyncScope` and provide its
/// resulting services to `self`. Scoped resources acquired by `layer` are
/// deterministically finalized when the stream's scope closes. Pass `local_=true`
/// to build with a fresh isolated `@Layer.MemoMap`.
pub fn[A, E] Stream::provide(
  self : Stream[A, E],
  layer : @Layer.Layer[E],
  local_~ : Bool = false,
  memo? : @Layer.MemoMap,
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let outer = active_context()
    let exit = if local_ {
      layer.build_with_memo_map(@Layer.MemoMap::new(), scope, input=outer)
    } else {
      layer.build_scoped(scope, memo?, input=outer)
    }
    match exit {
      ExitSuccess(built) => {
        let merged = outer.merge(built)
        let pull = with_context_noraise(merged, () => self.to_pull(scope, group))
        Pull::new(() => with_context_noraise(merged, () => pull.next()))
      }
      ExitFailure(cause) => Pull::halt(cause)
    }
  })
}

///|
/// Transform the active `@Layer.Context` with `f` before opening and pulling
/// this `Stream`.
pub fn[A, E] Stream::update_context(
  self : Stream[A, E],
  f : (@Layer.Context) -> @Layer.Context,
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let next = f(active_context())
    let pull = with_context_noraise(next, () => self.to_pull(scope, group))
    Pull::new(() => with_context_noraise(next, () => pull.next()))
  })
}

///|
/// Update the service bound to `tag` in the active `@Layer.Context` via `f`
/// before opening and pulling this `Stream`.
pub fn[S, A, E] Stream::update_service(
  self : Stream[A, E],
  tag : @Layer.ServiceTag[S],
  f : (S) -> S,
) -> Stream[A, E] {
  self.update_context(ctx => ctx.update(tag, f))
}

///|
/// Run a stream of `Bytes` chunks and materialize their concatenation into a
/// contiguous mutable `FixedArray[Byte]` buffer (Effect v4 `Stream.mkArrayBuffer` parity).
pub async fn[E] Stream::mk_array_buffer(
  self : Stream[Bytes, E],
) -> @Concurrent.Outcome[FixedArray[Byte], E] noraise {
  self
  .mk_bytes()
  .map(bytes => {
    let n = bytes.length()
    let out : FixedArray[Byte] = FixedArray::make(n, b'\x00')
    for i in 0..<n {
      out[i] = bytes[i]
    }
    out
  })
}
