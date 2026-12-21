/// - **Overlay**: raii-async — Chunked `Stream` transformations, scoping combinators, concurrent `map_async` / `merge_all`, timed `grouped_within` / `debounce` / `throttle`, and `split_lines`.

///|
priv enum MergeMsg[A, E] {
  Chunk(Array[A])
  ProducerDone
  ProducerHalt(@Concurrent.Cause[E])
}

///|
priv enum OrderedSlot[B, E] {
  Pending(@Async.Deferred[B, E])
  UpstreamEnd
  UpstreamHalt(@Concurrent.Cause[E])
}

///|
/// Spawn a scoped background producer task that pulls `upstream` inside its own
/// `AsyncScope` and `TaskGroup` and forwards `PullStep[A, E]` values into a bounded
/// `@aqueue.Queue`. Closing `scope` closes the queue, cancels the producer, and awaits
/// full teardown of all upstream finalizers.
async fn[A, E] spawn_upstream_pump(
  upstream : Stream[A, E],
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
  buffer_size : Int32,
  label : String,
) -> @aqueue.Queue[PullStep[A, E]] noraise {
  let cap = clamp_positive(buffer_size)
  let q : @aqueue.Queue[PullStep[A, E]] = @aqueue.Queue(kind=Blocking(cap))
  let stopped : Ref[Bool] = { val: false, }
  let task = group.spawn(no_wait=true, allow_failure=true, () => {
    let prod_scope = @Async.AsyncScope::new()
    let prod_exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
    let _ = @async.handle_cancellation(() => {
      @async.with_task_group(up_group => {
        let inner = @async.handle_cancellation(() => {
          let up_pull = upstream.to_pull(prod_scope, up_group)
          for ;; {
            if stopped.val || @async.is_being_cancelled() {
              prod_exit.val = Interrupted(
                UserRequested("\{label} producer cancelled"),
              )
              break
            }
            match up_pull.next() {
              Emit(chunk) =>
                if !chunk.is_empty() {
                  let put_ok = @async.handle_cancellation(() => {
                    q.put(Emit(chunk))
                    true
                  }) catch {
                    _ => Some(false)
                  }
                  match put_ok {
                    Some(true) => ()
                    _ => {
                      prod_exit.val = Interrupted(
                        UserRequested("\{label} queue closed"),
                      )
                      break
                    }
                  }
                }
              End => {
                let _ = @async.handle_cancellation(() => q.put(End)) catch {
                  _ => None
                }
                break
              }
              Halt(cause) => {
                prod_exit.val = cause_to_exit_status(cause)
                let _ = @async.handle_cancellation(() => q.put(Halt(cause))) catch {
                  _ => None
                }
                break
              }
            }
          }
        }) catch {
          err => {
            let defect : @Concurrent.Defect = {
              message: "\{label} producer raised: \{@debug.to_string(err)}",
              location: label,
            }
            prod_exit.val = Defected(defect)
            let _ = @async.handle_cancellation(() => {
              q.put(Halt(@Concurrent.Cause::die(defect)))
            }) catch {
              _ => None
            }
            Some(())
          }
        }
        if inner is None {
          prod_exit.val = Interrupted(
            UserRequested("\{label} producer cancelled"),
          )
        }
        ignore(prod_scope.close_sequential(prod_exit.val, 5000))
      })
    }) catch {
      _ => None
    }
    if !prod_scope.is_closed() {
      ignore(prod_scope.close_sequential(prod_exit.val, 5000))
    }
  })
  ignore(
    scope.add_finalizer_or_run(label, _exit => {
      stopped.val = true
      q.close(clear=true)
      task.cancel()
      @async.protect_from_cancel(() => ignore(task.wait())) catch {
        _ => ()
      }
      Ok(())
    }),
  )
  q
}

///|
/// Transform every emitted element with pure function `f`, preserving chunk boundaries.
pub fn[A, B, E] Stream::map(self : Stream[A, E], f : (A) -> B) -> Stream[B, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[B] = Array(capacity=chunk.length())
              for x in chunk {
                out.push(f(x))
              }
              return Emit(out)
            }
          End => return End
          Halt(c) => return Halt(c)
        }
      }
    })
  })
}

///|
/// Transform each emitted chunk as an `ArrayView[A]` into a new chunk `Array[B]`,
/// matching Effect `Stream.mapArray`: empty input chunks are skipped, but an
/// empty output chunk produced by `f` is emitted as-is.
#alias(map_array)
pub fn[A, B, E] Stream::map_chunks(
  self : Stream[A, E],
  f : (ArrayView[A]) -> Array[B],
) -> Stream[B, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) => if !chunk.is_empty() { return Emit(f(chunk[:])) }
          End => return End
          Halt(c) => return Halt(c)
        }
      }
    })
  })
}

///|
/// Transform typed domain errors `E -> E2` inside halting causes while preserving
/// emitted elements, defects, interrupts, and cleanup failures.
pub fn[A, E, E2] Stream::map_error(
  self : Stream[A, E],
  f : (E) -> E2,
) -> Stream[A, E2] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    Pull::new(() => {
      match up.next() {
        Emit(chunk) => Emit(chunk)
        End => End
        Halt(c) => Halt(c.map_error(f))
      }
    })
  })
}

///|
/// Transform each element asynchronously with bounded concurrency (`max_concurrency`,
/// default `1`). When `unordered` is `false` (default), results are emitted in upstream
/// order; when `unordered` is `true`, results are emitted as soon as each task completes.
/// All in-flight workers and upstream resources are deterministically cancelled when
/// the enclosing `AsyncScope` closes early (e.g., on `take(n)` or failure).
pub fn[A, B, E] Stream::map_async(
  self : Stream[A, E],
  f : async (A) -> @Concurrent.Outcome[B, E],
  max_concurrency~ : Int32 = 1,
  unordered~ : Bool = false,
) -> Stream[B, E] {
  let conc = clamp_positive(max_concurrency)
  if conc <= 1 {
    return Stream::from_pull((scope, group) => {
      let up = self.to_pull(scope, group)
      let buf : Ref[Array[A]] = { val: [], }
      let idx : Ref[Int32] = { val: 0, }
      let done : Ref[Bool] = { val: false, }
      Pull::new(() => {
        if done.val {
          return End
        }
        for ;; {
          if idx.val < buf.val.length() {
            let item = buf.val[idx.val]
            idx.val = idx.val + 1
            if @async.is_being_cancelled() {
              done.val = true
              return Halt(
                @Concurrent.Cause::interrupt(
                  UserRequested("map_async sequential cancelled"),
                ),
              )
            }
            let out : @Concurrent.Outcome[B, E] = match
              (@async.handle_cancellation(() => f(item)) catch {
                err =>
                  Some(
                    @Concurrent.Outcome::Defect({
                      message: "map_async raised: \{@debug.to_string(err)}",
                      location: "Stream::map_async",
                    }),
                  )
              }) {
              Some(o) => o
              None =>
                @Concurrent.Outcome::Interrupted(
                  UserRequested("map_async sequential cancelled"),
                )
            }
            match out {
              Success(b) => return Emit([b])
              other => {
                done.val = true
                return Halt(other.to_cause())
              }
            }
          }
          match up.next() {
            Emit(chunk) => {
              buf.val = chunk
              idx.val = 0
            }
            End => {
              done.val = true
              return End
            }
            Halt(c) => {
              if !is_cancelled_pull(c) {
                done.val = true
              }
              return Halt(c)
            }
          }
        }
      })
    })
  }
  if unordered {
    return Stream::from_pull((scope, group) => {
      let out_q : @aqueue.Queue[PullStep[B, E]] = @aqueue.Queue(
        kind=Blocking(conc * 2),
      )
      let sem = @Async.MultiSemaphore::new(conc)
      let in_flight : Ref[Int32] = { val: 0, }
      let idle_cond = @cond_var.Cond()
      let stopped : Ref[Bool] = { val: false, }
      let halted : Ref[Bool] = { val: false, }
      let coord = group.spawn(no_wait=true, allow_failure=true, () => {
        let up_scope = @Async.AsyncScope::new()
        let up_exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
        let _ = @async.handle_cancellation(() => {
          @async.with_task_group(work_group => {
            let inner = @async.handle_cancellation(() => {
              let up_pull = self.to_pull(up_scope, work_group)
              for ;; {
                if stopped.val || halted.val || @async.is_being_cancelled() {
                  if up_exit.val is Succeeded {
                    up_exit.val = Interrupted(
                      UserRequested("map_async unordered cancelled"),
                    )
                  }
                  break
                }
                match up_pull.next() {
                  Emit(chunk) =>
                    for item in chunk {
                      if stopped.val ||
                        halted.val ||
                        @async.is_being_cancelled() {
                        break
                      }
                      if !sem.acquire(1) {
                        break
                      }
                      if stopped.val ||
                        halted.val ||
                        @async.is_being_cancelled() {
                        sem.release(1)
                        break
                      }
                      in_flight.val = in_flight.val + 1
                      work_group.spawn_bg(allow_failure=true, () => {
                        defer {
                          sem.release(1)
                          in_flight.val = in_flight.val - 1
                          if in_flight.val == 0 {
                            idle_cond.broadcast()
                          }
                        }
                        let res : @Concurrent.Outcome[B, E] = match
                          (@async.handle_cancellation(() => f(item)) catch {
                            err =>
                              Some(
                                @Concurrent.Outcome::Defect({
                                  message: "map_async raised: \{@debug.to_string(err)}",
                                  location: "Stream::map_async",
                                }),
                              )
                          }) {
                          Some(o) => o
                          None =>
                            @Concurrent.Outcome::Interrupted(
                              UserRequested("map_async worker cancelled"),
                            )
                        }
                        if stopped.val || halted.val {
                          return
                        }
                        match res {
                          Success(b) => {
                            let _ = @async.handle_cancellation(() => {
                              out_q.put(Emit([b]))
                            }) catch {
                              _ => None
                            }
                          }
                          other =>
                            if !halted.val {
                              halted.val = true
                              up_exit.val = other.exit_status()
                              let _ = @async.handle_cancellation(() => {
                                out_q.put(Halt(other.to_cause()))
                              }) catch {
                                _ => None
                              }
                              work_group.return_immediately()
                            }
                        }
                      })
                    }
                  End => {
                    for ;; {
                      if in_flight.val == 0 || halted.val || stopped.val {
                        break
                      }
                      let w = @async.handle_cancellation(() => idle_cond.wait()) catch {
                        _ => None
                      }
                      if w is None {
                        break
                      }
                    }
                    if !halted.val && !stopped.val {
                      let _ = @async.handle_cancellation(() => out_q.put(End)) catch {
                        _ => None
                      }
                    }
                    break
                  }
                  Halt(cause) => {
                    up_exit.val = cause_to_exit_status(cause)
                    if !halted.val {
                      halted.val = true
                      let _ = @async.handle_cancellation(() => {
                        out_q.put(Halt(cause))
                      }) catch {
                        _ => None
                      }
                      work_group.return_immediately()
                    }
                    break
                  }
                }
              }
            }) catch {
              _ => Some(())
            }
            if inner is None && up_exit.val is Succeeded {
              up_exit.val = Interrupted(
                UserRequested("map_async unordered cancelled"),
              )
            }
            ignore(up_scope.close_sequential(up_exit.val, 5000))
          })
        }) catch {
          _ => None
        }
        if !up_scope.is_closed() {
          ignore(up_scope.close_sequential(up_exit.val, 5000))
        }
      })
      let teardown : async (@Concurrent.ExitStatus) -> Result[Unit, String] = _exit => {
        stopped.val = true
        out_q.close(clear=true)
        coord.cancel()
        @async.protect_from_cancel(() => ignore(coord.wait())) catch {
          _ => ()
        }
        Ok(())
      }
      ignore(
        scope.add_finalizer_or_run("Stream::map_async.unordered", teardown),
      )
      let done : Ref[Bool] = { val: false, }
      Pull::new(() => {
        if done.val {
          return End
        }
        let mut step_opt : PullStep[B, E]? = None
        let mut closed = false
        let status = @async.handle_cancellation(() => {
          step_opt = Some(out_q.get())
        }) catch {
          _ => {
            closed = true
            Some(())
          }
        }
        if status is None {
          done.val = true
          return Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("map_async consumer cancelled"),
            ),
          )
        }
        if closed {
          done.val = true
          return End
        }
        match step_opt {
          Some(Emit(c)) => Emit(c)
          Some(End) | None => {
            done.val = true
            End
          }
          Some(Halt(c)) => {
            done.val = true
            stopped.val = true
            out_q.close(clear=true)
            coord.cancel()
            @async.protect_from_cancel(() => ignore(coord.wait())) catch {
              _ => ()
            }
            Halt(c)
          }
        }
      })
    })
  }
  // Ordered concurrent map_async: bounded FIFO slot queue + MultiSemaphore permit bound.
  Stream::from_pull((scope, group) => {
    let slots : @aqueue.Queue[OrderedSlot[B, E]] = @aqueue.Queue(
      kind=Blocking(conc),
    )
    let sem = @Async.MultiSemaphore::new(conc)
    let stopped : Ref[Bool] = { val: false, }
    let coord = group.spawn(no_wait=true, allow_failure=true, () => {
      let up_scope = @Async.AsyncScope::new()
      let up_exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
      let _ = @async.handle_cancellation(() => {
        @async.with_task_group(work_group => {
          let inner = @async.handle_cancellation(() => {
            let up_pull = self.to_pull(up_scope, work_group)
            for ;; {
              if stopped.val || @async.is_being_cancelled() {
                up_exit.val = Interrupted(
                  UserRequested("map_async ordered cancelled"),
                )
                break
              }
              match up_pull.next() {
                Emit(chunk) =>
                  for item in chunk {
                    if stopped.val || @async.is_being_cancelled() {
                      break
                    }
                    if !sem.acquire(1) {
                      break
                    }
                    if stopped.val || @async.is_being_cancelled() {
                      sem.release(1)
                      break
                    }
                    let d : @Async.Deferred[B, E] = @Async.Deferred::new()
                    let put_ok = @async.handle_cancellation(() => {
                      slots.put(OrderedSlot::Pending(d))
                      true
                    }) catch {
                      _ => Some(false)
                    }
                    match put_ok {
                      Some(true) =>
                        work_group.spawn_bg(allow_failure=true, () => {
                          defer {
                            sem.release(1)
                            if !d.is_done() {
                              ignore(
                                d.interrupt(
                                  UserRequested("map_async worker cancelled"),
                                ),
                              )
                            }
                          }
                          let res : @Concurrent.Outcome[B, E] = match
                            (@async.handle_cancellation(() => f(item)) catch {
                              err =>
                                Some(
                                  @Concurrent.Outcome::Defect({
                                    message: "map_async raised: \{@debug.to_string(err)}",
                                    location: "Stream::map_async",
                                  }),
                                )
                            }) {
                            Some(o) => o
                            None =>
                              @Concurrent.Outcome::Interrupted(
                                UserRequested("map_async worker cancelled"),
                              )
                          }
                          ignore(
                            d.complete(@Concurrent.Exit::from_outcome(res)),
                          )
                        })
                      _ => {
                        sem.release(1)
                        break
                      }
                    }
                  }
                End => {
                  let _ = @async.handle_cancellation(() => {
                    slots.put(OrderedSlot::UpstreamEnd)
                  }) catch {
                    _ => None
                  }
                  break
                }
                Halt(cause) => {
                  up_exit.val = cause_to_exit_status(cause)
                  let _ = @async.handle_cancellation(() => {
                    slots.put(OrderedSlot::UpstreamHalt(cause))
                  }) catch {
                    _ => None
                  }
                  break
                }
              }
            }
          }) catch {
            _ => Some(())
          }
          if inner is None {
            up_exit.val = Interrupted(
              UserRequested("map_async ordered cancelled"),
            )
          }
          ignore(up_scope.close_sequential(up_exit.val, 5000))
        })
      }) catch {
        _ => None
      }
      if !up_scope.is_closed() {
        ignore(up_scope.close_sequential(up_exit.val, 5000))
      }
    })
    let teardown : async (@Concurrent.ExitStatus) -> Result[Unit, String] = _exit => {
      stopped.val = true
      slots.close(clear=true)
      coord.cancel()
      @async.protect_from_cancel(() => ignore(coord.wait())) catch {
        _ => ()
      }
      Ok(())
    }
    ignore(scope.add_finalizer_or_run("Stream::map_async.ordered", teardown))
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      let mut slot_opt : OrderedSlot[B, E]? = None
      let mut closed = false
      let status = @async.handle_cancellation(() => slot_opt = Some(slots.get())) catch {
        _ => {
          closed = true
          Some(())
        }
      }
      if status is None {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("map_async consumer cancelled"),
          ),
        )
      }
      if closed {
        done.val = true
        return End
      }
      match slot_opt {
        Some(Pending(d)) =>
          match d.wait() {
            ExitSuccess(b) => Emit([b])
            ExitFailure(cause) => {
              done.val = true
              stopped.val = true
              slots.close(clear=true)
              coord.cancel()
              @async.protect_from_cancel(() => ignore(coord.wait())) catch {
                _ => ()
              }
              Halt(cause)
            }
          }
        Some(UpstreamEnd) | None => {
          done.val = true
          End
        }
        Some(UpstreamHalt(cause)) => {
          done.val = true
          Halt(cause)
        }
      }
    })
  })
}

///|
/// Keep only elements satisfying `pred`, preserving chunked execution and skipping empty chunks.
pub fn[A, E] Stream::filter(
  self : Stream[A, E],
  pred : (A) -> Bool,
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let out : Array[A] = []
            for x in chunk {
              if pred(x) {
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
/// Simultaneously filter and map elements with `f : (A) -> B?`, skipping empty output chunks.
pub fn[A, B, E] Stream::filter_map(
  self : Stream[A, E],
  f : (A) -> B?,
) -> Stream[B, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let out : Array[B] = []
            for x in chunk {
              if f(x) is Some(y) {
                out.push(y)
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
/// Map each element `a` to an inner `Stream[B, E]` and concatenate the inner streams
/// sequentially. Each inner stream opens in its own forked child `AsyncScope` that is
/// deterministically closed as soon as that inner stream completes or fails.
pub fn[A, B, E] Stream::flat_map(
  self : Stream[A, E],
  f : (A) -> Stream[B, E],
) -> Stream[B, E] {
  Stream::from_pull((scope, group) => {
    let outer = self.to_pull(scope, group)
    let outer_buf : Ref[Array[A]] = { val: [], }
    let outer_idx : Ref[Int32] = { val: 0, }
    let inner_pull : Ref[Pull[B, E]?] = { val: None, }
    let inner_scope : Ref[@Async.AsyncScope?] = { val: None, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match inner_pull.val {
          Some(ip) =>
            match ip.next() {
              Emit(chunk) => if !chunk.is_empty() { return Emit(chunk) }
              End => {
                inner_pull.val = None
                match inner_scope.val {
                  Some(sc) => {
                    inner_scope.val = None
                    ignore(sc.close_sequential(Succeeded, 5000))
                  }
                  None => ()
                }
              }
              Halt(cause) => {
                done.val = true
                inner_pull.val = None
                match inner_scope.val {
                  Some(sc) => {
                    inner_scope.val = None
                    ignore(
                      sc.close_sequential(cause_to_exit_status(cause), 5000),
                    )
                  }
                  None => ()
                }
                return Halt(cause)
              }
            }
          None =>
            if outer_idx.val < outer_buf.val.length() {
              let item = outer_buf.val[outer_idx.val]
              outer_idx.val = outer_idx.val + 1
              match scope.fork() {
                Ok(child) => {
                  inner_scope.val = Some(child)
                  inner_pull.val = Some(f(item).to_pull(child, group))
                }
                Err(msg) => {
                  done.val = true
                  return Halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
                }
              }
            } else {
              match outer.next() {
                Emit(chunk) => {
                  outer_buf.val = chunk
                  outer_idx.val = 0
                }
                End => {
                  done.val = true
                  return End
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
  })
}

///|
/// Run synchronous side-effect `f` on every emitted element without altering elements or chunks.
pub fn[A, E] Stream::tap(self : Stream[A, E], f : (A) -> Unit) -> Stream[A, E] {
  self.map(a => {
    f(a)
    a
  })
}

///|
/// Run asynchronous effect `f` on every emitted element lazily (one element per pull so
/// downstream `take(n)` does not execute `f` on unconsumed elements).
pub fn[A, E] Stream::tap_async(
  self : Stream[A, E],
  f : async (A) -> @Concurrent.Outcome[Unit, E],
) -> Stream[A, E] {
  self.map_async(a => {
    match f(a) {
      Success(_) => @Concurrent.Outcome::Success(a)
      Failure(e) => @Concurrent.Outcome::Failure(e)
      Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
      InterruptedWithCleanup(r, fs) =>
        @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
      Defect(d) => @Concurrent.Outcome::Defect(d)
      FailureWithCleanup(e, fs) =>
        @Concurrent.Outcome::FailureWithCleanup(e, fs)
    }
  })
}

///|
/// Stateful running fold emitting `initial` first, followed by each accumulated state `f(acc, a)`.
pub fn[A, S, E] Stream::scan(
  self : Stream[A, E],
  initial : S,
  f : (S, A) -> S,
) -> Stream[S, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let state : Ref[S] = { val: initial, }
    let emitted_init : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if !emitted_init.val {
        emitted_init.val = true
        return Emit([state.val])
      }
      for ;; {
        match up.next() {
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
          End => return End
          Halt(c) => return Halt(c)
        }
      }
    })
  })
}

///|
/// Emit at most `n` elements from this stream, then immediately close the forked
/// upstream `AsyncScope` so upstream resources and background producers terminate promptly.
pub fn[A, E] Stream::take(self : Stream[A, E], n : Int32) -> Stream[A, E] {
  if n <= 0 {
    return Stream::empty()
  }
  Stream::from_pull((scope, group) => {
    let child = match scope.fork() {
      Ok(c) => c
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let up = self.to_pull(child, group)
    let remaining : Ref[Int32] = { val: n, }
    let closed : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if closed.val || remaining.val <= 0 {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let len = chunk.length()
              if len <= remaining.val {
                remaining.val = remaining.val - len
                if remaining.val == 0 {
                  closed.val = true
                  ignore(child.close_sequential(Succeeded, 5000))
                }
                return Emit(chunk)
              } else {
                let take_cnt = remaining.val
                let out : Array[A] = Array(capacity=take_cnt)
                for i in 0..<take_cnt {
                  out.push(chunk[i])
                }
                remaining.val = 0
                closed.val = true
                ignore(child.close_sequential(Succeeded, 5000))
                return Emit(out)
              }
            }
          End => {
            closed.val = true
            ignore(child.close_sequential(Succeeded, 5000))
            return End
          }
          Halt(cause) => {
            closed.val = true
            ignore(child.close_sequential(cause_to_exit_status(cause), 5000))
            return Halt(cause)
          }
        }
      }
    })
  })
}

///|
/// Skip the first `n` elements of this stream and emit all remaining elements.
pub fn[A, E] Stream::drop(self : Stream[A, E], n : Int32) -> Stream[A, E] {
  if n <= 0 {
    return self
  }
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let to_drop : Ref[Int32] = { val: n, }
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let len = chunk.length()
            if to_drop.val == 0 {
              if len > 0 {
                return Emit(chunk)
              }
            } else if len <= to_drop.val {
              to_drop.val = to_drop.val - len
            } else {
              let start = to_drop.val
              to_drop.val = 0
              let out : Array[A] = Array(capacity=len - start)
              for i in start..<len {
                out.push(chunk[i])
              }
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
/// Emit elements while `pred(a)` holds; as soon as an element fails `pred`,
/// immediately close the forked upstream `AsyncScope` and end the stream.
pub fn[A, E] Stream::take_while(
  self : Stream[A, E],
  pred : (A) -> Bool,
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let child = match scope.fork() {
      Ok(c) => c
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let up = self.to_pull(child, group)
    let closed : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if closed.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[A] = []
              let mut stopped = false
              for x in chunk {
                if pred(x) {
                  out.push(x)
                } else {
                  stopped = true
                  break
                }
              }
              if stopped {
                closed.val = true
                ignore(child.close_sequential(Succeeded, 5000))
                if out.is_empty() {
                  return End
                } else {
                  return Emit(out)
                }
              }
              return Emit(out)
            }
          End => {
            closed.val = true
            ignore(child.close_sequential(Succeeded, 5000))
            return End
          }
          Halt(cause) => {
            closed.val = true
            ignore(child.close_sequential(cause_to_exit_status(cause), 5000))
            return Halt(cause)
          }
        }
      }
    })
  })
}

///|
/// Drop leading elements while `pred(a)` holds, then emit the first non-matching
/// element and all subsequent elements unchanged.
pub fn[A, E] Stream::drop_while(
  self : Stream[A, E],
  pred : (A) -> Bool,
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let dropping : Ref[Bool] = { val: true, }
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) =>
            if !dropping.val {
              if !chunk.is_empty() {
                return Emit(chunk)
              }
            } else {
              let len = chunk.length()
              let mut first_keep = len
              for i in 0..<len {
                if !pred(chunk[i]) {
                  first_keep = i
                  break
                }
              }
              if first_keep < len {
                dropping.val = false
                let out : Array[A] = Array(capacity=len - first_keep)
                for i in first_keep..<len {
                  out.push(chunk[i])
                }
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
/// The leaf streams of `parts` in order, expanding nested concatenations
/// with an explicit stack (so a chain of any length cannot exhaust the
/// native stack).
fn[A, E] stream_concat_leaves(
  parts : Array[Stream[A, E]],
) -> Array[Stream[A, E]] {
  let leaves : Array[Stream[A, E]] = []
  let pending : Array[Stream[A, E]] = []
  for i = parts.length() - 1; i >= 0; i = i - 1 {
    pending.push(parts[i])
  }
  while pending.pop() is Some(s) {
    if s.concat_parts.is_empty() {
      leaves.push(s)
    } else {
      for i = s.concat_parts.length() - 1; i >= 0; i = i - 1 {
        pending.push(s.concat_parts[i])
      }
    }
  }
  leaves
}

///|
/// Run `parts` one after another. Nested concatenations are flattened when
/// the stream opens, so every pull goes straight to the running stream
/// whatever the nesting: a chain of n `concat` calls runs in O(n) instead
/// of O(n^2). Each stream runs in its own forked `AsyncScope`, closed before
/// the next one opens; the last stream's scope is left to the parent scope.
fn[A, E] stream_concat_parts(parts : Array[Stream[A, E]]) -> Stream[A, E] {
  let open_fn = async fn(
    scope : @Async.AsyncScope,
    group : @async.TaskGroup,
  ) -> Pull[A, E] {
    let leaves = stream_concat_leaves(parts)
    if leaves.is_empty() {
      return Pull::empty()
    }
    let index : Ref[Int32] = { val: 0, }
    let current_scope = match scope.fork() {
      Ok(c) => c
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let current_scope : Ref[@Async.AsyncScope] = { val: current_scope, }
    let current : Ref[Pull[A, E]] = {
      val: leaves[0].to_pull(current_scope.val, group),
    }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        let last = index.val == leaves.length() - 1
        match current.val.next() {
          Emit(chunk) => if !chunk.is_empty() { return Emit(chunk) }
          End => {
            if last {
              done.val = true
              return End
            }
            ignore(current_scope.val.close_sequential(Succeeded, 5000))
            index.val += 1
            match scope.fork() {
              Ok(next_scope) => {
                current_scope.val = next_scope
                current.val = leaves[index.val].to_pull(next_scope, group)
              }
              Err(msg) => {
                done.val = true
                return Halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
              }
            }
          }
          Halt(cause) => {
            if last {
              if !is_cancelled_pull(cause) {
                done.val = true
              }
              return Halt(cause)
            }
            done.val = true
            ignore(
              current_scope.val.close_sequential(
                cause_to_exit_status(cause),
                5000,
              ),
            )
            return Halt(cause)
          }
        }
      }
    })
  }
  { open_fn, concat_parts: parts, }
}

///|
/// Concatenate `self` followed by `other`. The forked `AsyncScope` of `self` is
/// closed immediately before opening `other`.
///
/// Nested concatenations are flattened: `a.concat(b).concat(c)` runs like
/// `Stream::concat_all([a, b, c])`, so building a stream from many `concat`
/// (or `append`/`prepend`) calls costs O(1) per pulled chunk rather than one
/// step per nesting level.
pub fn[A, E] Stream::concat(
  self : Stream[A, E],
  other : Stream[A, E],
) -> Stream[A, E] {
  stream_concat_parts([self, other])
}

///|
/// Run `streams` one after another (Effect 3's `Stream.concatAll`; Effect 4
/// spells it as a fold of `Stream.concat`). Each stream opens in its own
/// forked `AsyncScope` only after the previous one ended, and that scope is
/// closed before the next stream opens; a failure stops the concatenation.
/// Runs in linear time in the number of streams, nested concatenations
/// included, and an empty view gives an empty stream.
pub fn[A, E] Stream::concat_all(
  streams : ArrayView[Stream[A, E]],
) -> Stream[A, E] {
  stream_concat_parts(streams.to_owned())
}

///|
/// Append a single element `value` after this stream completes.
pub fn[A, E] Stream::append(self : Stream[A, E], value : A) -> Stream[A, E] {
  self.concat(Stream::succeed(value))
}

///|
/// Prepend a single element `value` before this stream begins.
pub fn[A, E] Stream::prepend(self : Stream[A, E], value : A) -> Stream[A, E] {
  Stream::succeed(value).concat(self)
}

///|
/// Pair elements from `self` and `other` positionally into `(A, B)`, ending as soon
/// as either stream ends and immediately closing both forked upstream scopes.
pub fn[A, B, E] Stream::zip(
  self : Stream[A, E],
  other : Stream[B, E],
) -> Stream[(A, B), E] {
  Stream::from_pull((scope, group) => {
    let left_scope = match scope.fork() {
      Ok(c) => c
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let right_scope = match scope.fork() {
      Ok(c) => c
      Err(msg) => {
        ignore(left_scope.close_sequential(Succeeded, 5000))
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
      }
    }
    let left = self.to_pull(left_scope, group)
    let right = other.to_pull(right_scope, group)
    let lbuf : Ref[Array[A]] = { val: [], }
    let lidx : Ref[Int32] = { val: 0, }
    let rbuf : Ref[Array[B]] = { val: [], }
    let ridx : Ref[Int32] = { val: 0, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        if lidx.val >= lbuf.val.length() {
          match left.next() {
            Emit(chunk) => {
              lbuf.val = chunk
              lidx.val = 0
              continue
            }
            End => {
              done.val = true
              ignore(left_scope.close_sequential(Succeeded, 5000))
              ignore(right_scope.close_sequential(Succeeded, 5000))
              return End
            }
            Halt(cause) => {
              done.val = true
              let ex = cause_to_exit_status(cause)
              ignore(left_scope.close_sequential(ex, 5000))
              ignore(right_scope.close_sequential(ex, 5000))
              return Halt(cause)
            }
          }
        }
        if ridx.val >= rbuf.val.length() {
          match right.next() {
            Emit(chunk) => {
              rbuf.val = chunk
              ridx.val = 0
              continue
            }
            End => {
              done.val = true
              ignore(left_scope.close_sequential(Succeeded, 5000))
              ignore(right_scope.close_sequential(Succeeded, 5000))
              return End
            }
            Halt(cause) => {
              done.val = true
              let ex = cause_to_exit_status(cause)
              ignore(left_scope.close_sequential(ex, 5000))
              ignore(right_scope.close_sequential(ex, 5000))
              return Halt(cause)
            }
          }
        }
        let lrem = lbuf.val.length() - lidx.val
        let rrem = rbuf.val.length() - ridx.val
        let n = if lrem < rrem { lrem } else { rrem }
        let out : Array[(A, B)] = Array(capacity=n)
        for _ in 0..<n {
          out.push((lbuf.val[lidx.val], rbuf.val[ridx.val]))
          lidx.val = lidx.val + 1
          ridx.val = ridx.val + 1
        }
        return Emit(out)
      }
    })
  })
}

///|
/// Deterministically interleave elements from `self` and `other` (alternating left/right),
/// draining the remaining stream once one side terminates.
pub fn[A, E] Stream::interleave(
  self : Stream[A, E],
  other : Stream[A, E],
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let left_scope = match scope.fork() {
      Ok(c) => c
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let right_scope = match scope.fork() {
      Ok(c) => c
      Err(msg) => {
        ignore(left_scope.close_sequential(Succeeded, 5000))
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
      }
    }
    let left = self.to_pull(left_scope, group)
    let right = other.to_pull(right_scope, group)
    let lbuf : Ref[Array[A]] = { val: [], }
    let lidx : Ref[Int32] = { val: 0, }
    let rbuf : Ref[Array[A]] = { val: [], }
    let ridx : Ref[Int32] = { val: 0, }
    let left_done : Ref[Bool] = { val: false, }
    let right_done : Ref[Bool] = { val: false, }
    let turn_left : Ref[Bool] = { val: true, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        if left_done.val && right_done.val {
          done.val = true
          return End
        }
        let use_left = if left_done.val {
          false
        } else if right_done.val {
          true
        } else {
          turn_left.val
        }
        if use_left {
          if lidx.val < lbuf.val.length() {
            let item = lbuf.val[lidx.val]
            lidx.val = lidx.val + 1
            if !right_done.val {
              turn_left.val = false
            }
            return Emit([item])
          }
          match left.next() {
            Emit(chunk) => {
              lbuf.val = chunk
              lidx.val = 0
            }
            End => {
              left_done.val = true
              ignore(left_scope.close_sequential(Succeeded, 5000))
              turn_left.val = false
            }
            Halt(cause) => {
              done.val = true
              let ex = cause_to_exit_status(cause)
              ignore(left_scope.close_sequential(ex, 5000))
              ignore(right_scope.close_sequential(ex, 5000))
              return Halt(cause)
            }
          }
        } else {
          if ridx.val < rbuf.val.length() {
            let item = rbuf.val[ridx.val]
            ridx.val = ridx.val + 1
            if !left_done.val {
              turn_left.val = true
            }
            return Emit([item])
          }
          match right.next() {
            Emit(chunk) => {
              rbuf.val = chunk
              ridx.val = 0
            }
            End => {
              right_done.val = true
              ignore(right_scope.close_sequential(Succeeded, 5000))
              turn_left.val = true
            }
            Halt(cause) => {
              done.val = true
              let ex = cause_to_exit_status(cause)
              ignore(left_scope.close_sequential(ex, 5000))
              ignore(right_scope.close_sequential(ex, 5000))
              return Halt(cause)
            }
          }
        }
      }
    })
  })
}

///|
/// Concurrently fan-in `streams` through a bounded `@aqueue.Queue` inside an
/// `AsyncScope`-bound `TaskGroup`. Each upstream stream runs in its own scoped
/// producer task; early downstream exit (e.g., `take(n)`), failure, or cancellation
/// closes the queue, cancels all producers, and awaits their full finalization.
pub fn[A, E] Stream::merge_all(
  streams : ArrayView[Stream[A, E]],
  buffer_size~ : Int32 = 16,
) -> Stream[A, E] {
  if streams.is_empty() {
    return Stream::empty()
  }
  let sources = streams.to_owned()
  if buffer_size <= 0 {
    return merge_all_rendezvous(sources)
  }
  let cap = clamp_positive(buffer_size)
  Stream::from_pull((scope, group) => {
    let queue : @aqueue.Queue[MergeMsg[A, E]] = @aqueue.Queue(
      kind=Blocking(cap),
    )
    let tasks : Array[@async.Task[Unit]] = []
    let stopped : Ref[Bool] = { val: false, }
    let active_producers : Ref[Int32] = { val: sources.length(), }
    for src in sources {
      let s = src
      let t = group.spawn(no_wait=true, allow_failure=true, () => {
        let prod_scope = @Async.AsyncScope::new()
        let prod_exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
        let _ = @async.handle_cancellation(() => {
          @async.with_task_group(up_group => {
            let inner = @async.handle_cancellation(() => {
              let up_pull = s.to_pull(prod_scope, up_group)
              for ;; {
                if stopped.val || @async.is_being_cancelled() {
                  prod_exit.val = Interrupted(
                    UserRequested("merge producer cancelled"),
                  )
                  break
                }
                match up_pull.next() {
                  Emit(chunk) =>
                    if !chunk.is_empty() {
                      let put_ok = @async.handle_cancellation(() => {
                        queue.put(MergeMsg::Chunk(chunk))
                        true
                      }) catch {
                        _ => Some(false)
                      }
                      match put_ok {
                        Some(true) => ()
                        _ => {
                          prod_exit.val = Interrupted(
                            UserRequested("merge queue closed"),
                          )
                          break
                        }
                      }
                    }
                  End => {
                    let _ = @async.handle_cancellation(() => {
                      queue.put(MergeMsg::ProducerDone)
                    }) catch {
                      _ => None
                    }
                    break
                  }
                  Halt(cause) => {
                    prod_exit.val = cause_to_exit_status(cause)
                    let _ = @async.handle_cancellation(() => {
                      queue.put(MergeMsg::ProducerHalt(cause))
                    }) catch {
                      _ => None
                    }
                    break
                  }
                }
              }
            }) catch {
              err => {
                let defect : @Concurrent.Defect = {
                  message: "merge producer raised: \{@debug.to_string(err)}",
                  location: "Stream::merge_all",
                }
                prod_exit.val = Defected(defect)
                let _ = @async.handle_cancellation(() => {
                  queue.put(
                    MergeMsg::ProducerHalt(@Concurrent.Cause::die(defect)),
                  )
                }) catch {
                  _ => None
                }
                Some(())
              }
            }
            if inner is None {
              prod_exit.val = Interrupted(
                UserRequested("merge producer cancelled"),
              )
            }
            ignore(prod_scope.close_sequential(prod_exit.val, 5000))
          })
        }) catch {
          _ => None
        }
        if !prod_scope.is_closed() {
          ignore(prod_scope.close_sequential(prod_exit.val, 5000))
        }
      })
      tasks.push(t)
    }
    let cancel_all : async (@Concurrent.ExitStatus) -> Result[Unit, String] = _exit => {
      stopped.val = true
      queue.close(clear=true)
      for t in tasks {
        t.cancel()
      }
      for t in tasks {
        @async.protect_from_cancel(() => ignore(t.wait())) catch {
          _ => ()
        }
      }
      Ok(())
    }
    ignore(scope.add_finalizer_or_run("Stream::merge_all", cancel_all))
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        if active_producers.val <= 0 {
          done.val = true
          return End
        }
        let mut msg_opt : MergeMsg[A, E]? = None
        let mut closed = false
        let status = @async.handle_cancellation(() => {
          msg_opt = Some(queue.get())
        }) catch {
          _ => {
            closed = true
            Some(())
          }
        }
        if status is None {
          done.val = true
          return Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("merge consumer cancelled"),
            ),
          )
        }
        if closed {
          done.val = true
          return End
        }
        match msg_opt {
          Some(Chunk(c)) => return Emit(c)
          Some(ProducerDone) => {
            active_producers.val = active_producers.val - 1
            if active_producers.val <= 0 {
              done.val = true
              return End
            }
          }
          Some(ProducerHalt(cause)) => {
            done.val = true
            stopped.val = true
            queue.close(clear=true)
            for t in tasks {
              t.cancel()
            }
            for t in tasks {
              @async.protect_from_cancel(() => ignore(t.wait())) catch {
                _ => ()
              }
            }
            return Halt(cause)
          }
          None => {
            done.val = true
            return End
          }
        }
      }
    })
  })
}

///|
/// Capacity-0 rendezvous fan-in matching Effect's `Channel.merge` (`Queue.bounded(0)`):
/// each producer suspends on its offered chunk until the consumer takes it, and a
/// sibling failure switches the rendezvous to closing so already-offered chunks are
/// delivered before the failure halts the merged stream.
fn[A, E] merge_all_rendezvous(sources : Array[Stream[A, E]]) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let pending_chunks : @deque.Deque[(Array[A], Ref[Bool], @cond_var.Cond)] = @deque.Deque([],
    )
    let tasks : Array[@async.Task[Unit]] = []
    let stopped : Ref[Bool] = { val: false, }
    let halt_cause : Ref[@Concurrent.Cause[E]?] = { val: None, }
    let active_producers : Ref[Int32] = { val: sources.length(), }
    let consumer_cond = @cond_var.Cond()
    for src in sources {
      let s = src
      let t = group.spawn(no_wait=true, allow_failure=true, () => {
        let prod_scope = @Async.AsyncScope::new()
        let prod_exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
        let _ = @async.handle_cancellation(() => {
          @async.with_task_group(up_group => {
            let inner = @async.handle_cancellation(() => {
              let up_pull = s.to_pull(prod_scope, up_group)
              for ;; {
                if stopped.val || @async.is_being_cancelled() {
                  prod_exit.val = Interrupted(
                    UserRequested("merge producer cancelled"),
                  )
                  break
                }
                match up_pull.next() {
                  Emit(chunk) =>
                    if !chunk.is_empty() {
                      if stopped.val || @async.is_being_cancelled() {
                        prod_exit.val = Interrupted(
                          UserRequested("merge producer cancelled"),
                        )
                        break
                      }
                      let taken : Ref[Bool] = { val: false, }
                      let ack = @cond_var.Cond()
                      pending_chunks.push_back((chunk, taken, ack))
                      consumer_cond.signal()
                      let wait_ok = @async.handle_cancellation(() => {
                        while !taken.val && !stopped.val {
                          ack.wait()
                        }
                        true
                      }) catch {
                        _ => Some(false)
                      }
                      match wait_ok {
                        Some(true) =>
                          if stopped.val {
                            prod_exit.val = Interrupted(
                              UserRequested("merge queue closed"),
                            )
                            break
                          }
                        _ => {
                          prod_exit.val = Interrupted(
                            UserRequested("merge producer cancelled"),
                          )
                          break
                        }
                      }
                    }
                  End => break
                  Halt(cause) => {
                    prod_exit.val = cause_to_exit_status(cause)
                    if halt_cause.val is None {
                      halt_cause.val = Some(cause)
                    }
                    stopped.val = true
                    break
                  }
                }
              }
            }) catch {
              err => {
                let defect : @Concurrent.Defect = {
                  message: "merge producer raised: \{@debug.to_string(err)}",
                  location: "Stream::merge_all",
                }
                prod_exit.val = Defected(defect)
                if halt_cause.val is None {
                  halt_cause.val = Some(@Concurrent.Cause::die(defect))
                }
                stopped.val = true
                Some(())
              }
            }
            if inner is None {
              prod_exit.val = Interrupted(
                UserRequested("merge producer cancelled"),
              )
            }
            ignore(prod_scope.close_sequential(prod_exit.val, 5000))
          })
        }) catch {
          _ => None
        }
        if !prod_scope.is_closed() {
          ignore(prod_scope.close_sequential(prod_exit.val, 5000))
        }
        active_producers.val = active_producers.val - 1
        consumer_cond.signal()
      })
      tasks.push(t)
    }
    let cancel_all : async (@Concurrent.ExitStatus) -> Result[Unit, String] = _exit => {
      stopped.val = true
      while pending_chunks.pop_front() is Some((_, taken, ack)) {
        taken.val = true
        ack.signal()
      }
      consumer_cond.signal()
      for t in tasks {
        t.cancel()
      }
      for t in tasks {
        @async.protect_from_cancel(() => ignore(t.wait())) catch {
          _ => ()
        }
      }
      Ok(())
    }
    ignore(scope.add_finalizer_or_run("Stream::merge_all", cancel_all))
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match pending_chunks.pop_front() {
          Some((chunk, taken, ack)) => {
            taken.val = true
            ack.signal()
            return Emit(chunk)
          }
          None => ()
        }
        if halt_cause.val is Some(cause) {
          done.val = true
          stopped.val = true
          for t in tasks {
            t.cancel()
          }
          for t in tasks {
            @async.protect_from_cancel(() => ignore(t.wait())) catch {
              _ => ()
            }
          }
          return Halt(cause)
        }
        if active_producers.val <= 0 {
          done.val = true
          return End
        }
        let status = @async.handle_cancellation(() => consumer_cond.wait()) catch {
          _ => None
        }
        if status is None {
          done.val = true
          return Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("merge consumer cancelled"),
            ),
          )
        }
      }
    })
  })
}

///|
/// Concurrently merge `self` and `other` via `Stream::merge_all`.
pub fn[A, E] Stream::merge(
  self : Stream[A, E],
  other : Stream[A, E],
  buffer_size~ : Int32 = 0,
) -> Stream[A, E] {
  Stream::merge_all([self, other][:], buffer_size~)
}

///|
/// Partition elements into fixed-size arrays of `chunk_size`, flushing any final
/// non-empty partial batch when upstream ends or fails (the batch is emitted before
/// the failure, as Effect's `Stream.grouped` does).
pub fn[A, E] Stream::grouped(
  self : Stream[A, E],
  chunk_size : Int32,
) -> Stream[Array[A], E] {
  let size = clamp_positive(chunk_size)
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let acc : Ref[Array[A]] = { val: [], }
    let done : Ref[Bool] = { val: false, }
    let pending_halt : Ref[@Concurrent.Cause[E]?] = { val: None, }
    Pull::new(() => {
      if pending_halt.val is Some(cause) {
        pending_halt.val = None
        return Halt(cause)
      }
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let batches : Array[Array[A]] = []
            for x in chunk {
              acc.val.push(x)
              if acc.val.length() == size {
                batches.push(acc.val)
                acc.val = []
              }
            }
            if !batches.is_empty() {
              return Emit(batches)
            }
          }
          End => {
            done.val = true
            if !acc.val.is_empty() {
              let last = acc.val
              acc.val = []
              return Emit([last])
            }
            return End
          }
          Halt(cause) => {
            done.val = true
            if !acc.val.is_empty() && !is_cancelled_pull(cause) {
              let last = acc.val
              acc.val = []
              pending_halt.val = Some(cause)
              return Emit([last])
            }
            acc.val = []
            return Halt(cause)
          }
        }
      }
    })
  })
}

///|
/// Group elements into batches of at most `max_size`, flushing immediately when a
/// batch reaches `max_size` OR flushing a partial non-empty batch after `window`
/// elapses since the batch started.
/// Accepts any `@Concurrent.ToDuration` (`Duration`, `Int32`/`Int64`/`Double` milliseconds).
/// The window timer runs on `clock` (the wall clock by default), so
/// `@Async.AsyncClock::from_test_clock` makes batching deterministic (Effect
/// `Stream.groupedWithin`).
pub fn[A, E, D : @Concurrent.ToDuration] Stream::grouped_within(
  self : Stream[A, E],
  max_size : Int32,
  window : D,
  clock? : @Async.AsyncClock,
) -> Stream[Array[A], E] {
  grouped_within_impl(
    self,
    clamp_positive(max_size),
    clamp_positive(duration_to_ms_i32(window)),
    clock,
  )
}

///|
/// Shared implementation of `grouped_within`:
/// `clock=None` keeps the original `@async` wall-clock timer path.
fn[A, E] grouped_within_impl(
  upstream : Stream[A, E],
  size : Int32,
  win : Int32,
  clock : @Async.AsyncClock?,
) -> Stream[Array[A], E] {
  Stream::from_pull((scope, group) => {
    let up_q = spawn_upstream_pump(
      upstream, scope, group, 16, "Stream::grouped_within",
    )
    let pending : @deque.Deque[A] = @deque.Deque([])
    let done : Ref[Bool] = { val: false, }
    let pending_halt : Ref[@Concurrent.Cause[E]?] = { val: None, }
    Pull::new(() => {
      if done.val {
        return End
      }
      match pending_halt.val {
        Some(c) => {
          pending_halt.val = None
          done.val = true
          return Halt(c)
        }
        None => ()
      }
      let batch : Array[A] = []
      while batch.length() < size && pending.pop_front() is Some(item) {
        batch.push(item)
      }
      if batch.length() == size {
        return Emit([batch])
      }
      // Wait without window timer while batch is still empty (never emit empty batches).
      while batch.is_empty() {
        let mut step_opt : PullStep[A, E]? = None
        let mut closed = false
        let st = @async.handle_cancellation(() => step_opt = Some(up_q.get())) catch {
          _ => {
            closed = true
            Some(())
          }
        }
        if st is None {
          done.val = true
          return Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("grouped_within cancelled"),
            ),
          )
        }
        if closed {
          done.val = true
          return End
        }
        match step_opt {
          Some(Emit(chunk)) =>
            for x in chunk {
              if batch.length() < size {
                batch.push(x)
              } else {
                pending.push_back(x)
              }
            }
          Some(End) | None => {
            done.val = true
            return End
          }
          Some(Halt(c)) => {
            done.val = true
            return Halt(c)
          }
        }
      }
      if batch.length() == size {
        return Emit([batch])
      }
      // Batch is non-empty and below max_size: fill until full, upstream ends, or window expires.
      let now_ms = () => {
        match clock {
          Some(c) => c.now_ms()
          None => @async.now()
        }
      }
      let deadline = now_ms() + win.to_int64()
      while batch.length() < size {
        let rem_i64 = deadline - now_ms()
        if rem_i64 <= 0L {
          break
        }
        let rem = rem_i64.to_int()
        let mut timed_out = false
        let mut step_opt : PullStep[A, E]? = None
        let mut closed = false
        let st = match clock {
          None =>
            @async.handle_cancellation(() => {
              match @async.with_timeout_opt(rem, () => up_q.get()) {
                Some(step) => step_opt = Some(step)
                None => timed_out = true
              }
            }) catch {
              _ => {
                closed = true
                Some(())
              }
            }
          Some(c) => {
            let out : @Concurrent.Outcome[PullStep[A, E]?, Unit] = c.timeout_outcome(
              @Concurrent.Duration::millis(rem_i64),
              () => pull_queue_outcome(up_q, "Stream::grouped_within cancelled"),
            )
            match out {
              Success(Some(step)) => {
                step_opt = Some(step)
                Some(())
              }
              Success(None) | Failure(_) | FailureWithCleanup(_, _) => {
                closed = true
                Some(())
              }
              Interrupted(TimedOut(_))
              | InterruptedWithCleanup(TimedOut(_), _) => {
                timed_out = true
                Some(())
              }
              Interrupted(_) | InterruptedWithCleanup(_, _) => None
              Defect(d) => {
                done.val = true
                return Halt(@Concurrent.Cause::die(d))
              }
            }
          }
        }
        if st is None {
          done.val = true
          return Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("grouped_within cancelled"),
            ),
          )
        }
        if timed_out {
          break
        }
        if closed {
          done.val = true
          break
        }
        match step_opt {
          Some(Emit(chunk)) =>
            for x in chunk {
              if batch.length() < size {
                batch.push(x)
              } else {
                pending.push_back(x)
              }
            }
          Some(End) | None => {
            done.val = true
            break
          }
          Some(Halt(c)) => {
            pending_halt.val = Some(c)
            break
          }
        }
      }
      Emit([batch])
    })
  })
}

///|
/// Emit an element only after `quiet` elapses without another upstream
/// element arriving (emitting the latest element on quiet expiration or upstream `End`).
/// Accepts any `@Concurrent.ToDuration` (`Duration`, `Int32`/`Int64`/`Double` milliseconds)
/// and an optional `@Async.AsyncClock` (default `AsyncClock::live()`).
/// When `quiet` is zero, all elements pass through unmodified without dropping leading items.
pub fn[A, E, D : @Concurrent.ToDuration] Stream::debounce(
  self : Stream[A, E],
  quiet : D,
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> Stream[A, E] {
  let quiet_dur = quiet.to_duration()
  if quiet_dur.is_zero() {
    return self
  }
  Stream::from_pull((scope, group) => {
    let up_q = spawn_upstream_pump(self, scope, group, 16, "Stream::debounce")
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      let mut latest_opt : A? = None
      while latest_opt is None {
        let mut step_opt : PullStep[A, E]? = None
        let mut closed = false
        let st = @async.handle_cancellation(() => step_opt = Some(up_q.get())) catch {
          _ => {
            closed = true
            Some(())
          }
        }
        if st is None {
          done.val = true
          return Halt(
            @Concurrent.Cause::interrupt(UserRequested("debounce cancelled")),
          )
        }
        if closed {
          done.val = true
          return End
        }
        match step_opt {
          Some(Emit(chunk)) =>
            if !chunk.is_empty() {
              latest_opt = Some(chunk[chunk.length() - 1])
            }
          Some(End) | None => {
            done.val = true
            return End
          }
          Some(Halt(c)) => {
            done.val = true
            return Halt(c)
          }
        }
      }
      let mut latest = latest_opt.unwrap()
      for ;; {
        let step_out : @Concurrent.Outcome[PullStep[A, E]?, Unit] = clock.timeout_outcome(
          quiet_dur,
          () => pull_queue_outcome(up_q, "Stream::debounce cancelled"),
        )
        match step_out {
          Success(Some(Emit(chunk))) =>
            if !chunk.is_empty() {
              latest = chunk[chunk.length() - 1]
            }
          Success(Some(End)) | Success(None) => {
            done.val = true
            return Emit([latest])
          }
          Success(Some(Halt(c))) => {
            done.val = true
            return Halt(c)
          }
          Interrupted(TimedOut(_)) | InterruptedWithCleanup(TimedOut(_), _) =>
            return Emit([latest])
          Interrupted(reason) | InterruptedWithCleanup(reason, _) => {
            done.val = true
            return Halt(@Concurrent.Cause::interrupt(reason))
          }
          Defect(d) => {
            done.val = true
            return Halt(@Concurrent.Cause::die(d))
          }
          Failure(_) | FailureWithCleanup(_, _) => {
            done.val = true
            return Emit([latest])
          }
        }
      }
    })
  })
}

///|
/// Rate-limit emissions using a sliding window (default) or weighted token bucket
/// (when `cost?` is provided) allowing at most `max_items` (+ `burst`) units per
/// `window` duration, driven by `clock` (default `AsyncClock::live()`).
/// - When `shaping=true` (default), sleeps to shape emissions without dropping elements.
/// - When `shaping=false` (enforcing), drops elements that exceed the quota.
pub fn[A, E, D : @Concurrent.ToDuration] Stream::throttle(
  self : Stream[A, E],
  max_items : Int32,
  window : D,
  burst~ : Int32 = 0,
  shaping~ : Bool = true,
  cost? : (A) -> Int32,
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> Stream[A, E] {
  let win_dur = window.to_duration()
  if win_dur.is_zero() {
    return self
  }
  let extra = if burst < 0 { 0 } else { burst }
  match cost {
    Some(cost_fn) => {
      let units = if max_items < 0 { 0 } else { max_items }
      let max_tokens = (units + extra).to_double()
      let units_f = units.to_double()
      let win_ms_opt = win_dur.to_millis()
      Stream::from_pull((scope, group) => {
        let up = self.to_pull(scope, group)
        let tokens : Ref[Double] = { val: units_f, }
        let last_nanos : Ref[Int64] = { val: clock.current_time_nanos(), }
        let buf : Ref[Array[A]] = { val: [], }
        let idx : Ref[Int32] = { val: 0, }
        let done : Ref[Bool] = { val: false, }
        Pull::new(() => {
          if done.val {
            return End
          }
          for ;; {
            while idx.val >= buf.val.length() {
              match up.next() {
                Emit(chunk) => {
                  buf.val = chunk
                  idx.val = 0
                }
                End => {
                  done.val = true
                  return End
                }
                Halt(c) => {
                  if !is_cancelled_pull(c) {
                    done.val = true
                  }
                  return Halt(c)
                }
              }
            }
            let elem = buf.val[idx.val]
            idx.val = idx.val + 1
            let raw_cost = cost_fn(elem)
            let weight = if raw_cost <= 0 { 0 } else { raw_cost }
            if weight == 0 {
              return Emit([elem])
            }
            let now_nanos = clock.current_time_nanos()
            let available = match win_ms_opt {
              Some(win_ms) if win_ms > 0L && units > 0 => {
                let elapsed_nanos = if now_nanos > last_nanos.val {
                  now_nanos - last_nanos.val
                } else {
                  0L
                }
                let elapsed_ms = elapsed_nanos.to_double() / 1_000_000.0
                let cycles = elapsed_ms / win_ms.to_double()
                let refilled = tokens.val + cycles * units_f
                if refilled > max_tokens {
                  max_tokens
                } else {
                  refilled
                }
              }
              _ => tokens.val
            }
            let remaining = available - weight.to_double()
            if remaining >= 0.0 {
              tokens.val = remaining
              last_nanos.val = now_nanos
              return Emit([elem])
            }
            if !shaping {
              continue
            }
            match win_ms_opt {
              Some(win_ms) if win_ms > 0L && units > 0 => {
                let wait_cycles = -remaining / units_f
                let delay_f = wait_cycles * win_ms.to_double()
                let delay_ceil = delay_f.ceil().to_int64()
                let wait_ms = if delay_ceil > 0L { delay_ceil } else { 1L }
                if !clock.sleep_ms(wait_ms) {
                  done.val = true
                  return Halt(
                    @Concurrent.Cause::interrupt(
                      UserRequested("throttle cancelled"),
                    ),
                  )
                }
                tokens.val = remaining
                last_nanos.val = now_nanos
                return Emit([elem])
              }
              _ => {
                if !clock.sleep(@Concurrent.Duration::infinity()) {
                  done.val = true
                  return Halt(
                    @Concurrent.Cause::interrupt(
                      UserRequested("throttle cancelled"),
                    ),
                  )
                }
                return Emit([elem])
              }
            }
          }
        })
      })
    }
    None => {
      let units = if max_items < 0 { 0 } else { max_items }
      let limit = if units == 0 && extra == 0 {
        0
      } else {
        clamp_positive(max_items) + extra
      }
      let win_ms_opt = win_dur.to_millis()
      Stream::from_pull((scope, group) => {
        let up = self.to_pull(scope, group)
        let timestamps : @deque.Deque[Int64] = @deque.Deque([])
        let buf : Ref[Array[A]] = { val: [], }
        let idx : Ref[Int32] = { val: 0, }
        let done : Ref[Bool] = { val: false, }
        Pull::new(() => {
          if done.val {
            return End
          }
          for ;; {
            while idx.val >= buf.val.length() {
              match up.next() {
                Emit(chunk) => {
                  buf.val = chunk
                  idx.val = 0
                }
                End => {
                  done.val = true
                  return End
                }
                Halt(c) => {
                  if !is_cancelled_pull(c) {
                    done.val = true
                  }
                  return Halt(c)
                }
              }
            }
            let now = clock.now_ms()
            match win_ms_opt {
              Some(win_i64) =>
                while timestamps.front() is Some(ts) && now - ts >= win_i64 {
                  ignore(timestamps.pop_front())
                }
              None => ()
            }
            if timestamps.length() < limit {
              let avail = limit - timestamps.length()
              let rem = buf.val.length() - idx.val
              let take_cnt = if rem < avail { rem } else { avail }
              let out : Array[A] = Array(capacity=take_cnt)
              let emit_now = clock.now_ms()
              for _ in 0..<take_cnt {
                out.push(buf.val[idx.val])
                idx.val = idx.val + 1
                timestamps.push_back(emit_now)
              }
              return Emit(out)
            }
            if !shaping {
              // Enforcing mode: drop excess elements in the current window.
              idx.val = idx.val + 1
              continue
            }
            match win_ms_opt {
              Some(win_i64) if limit > 0 => {
                let oldest = timestamps.front().unwrap()
                let wait_i64 = oldest + win_i64 - now
                let wait_ms = if wait_i64 > 0L { wait_i64 } else { 1L }
                if !clock.sleep_ms(wait_ms) {
                  done.val = true
                  return Halt(
                    @Concurrent.Cause::interrupt(
                      UserRequested("throttle cancelled"),
                    ),
                  )
                }
              }
              _ =>
                if !clock.sleep(@Concurrent.Duration::infinity()) {
                  done.val = true
                  return Halt(
                    @Concurrent.Cause::interrupt(
                      UserRequested("throttle cancelled"),
                    ),
                  )
                }
            }
          }
        })
      })
    }
  }
}

///|
/// Deduplicate consecutive equal elements, emitting an element only when it differs
/// from the immediately preceding emitted element.
pub fn[A : Eq, E] Stream::changes(self : Stream[A, E]) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let last : Ref[A?] = { val: None, }
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let out : Array[A] = []
            for x in chunk {
              let same = match last.val {
                Some(prev) => prev == x
                None => false
              }
              if !same {
                last.val = Some(x)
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
/// Recover from typed domain failures (`Fail(e)`) by switching to `recover(e)`.
/// Defects and interruptions are never swallowed and propagate unchanged.
pub fn[A, E, E2] Stream::catch_all(
  self : Stream[A, E],
  recover : (E) -> Stream[A, E2],
) -> Stream[A, E2] {
  Stream::from_pull((scope, group) => {
    let primary_scope = match scope.fork() {
      Ok(c) => c
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let primary = self.to_pull(primary_scope, group)
    let fallback : Ref[Pull[A, E2]?] = { val: None, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match fallback.val {
          Some(fb) =>
            match fb.next() {
              Emit(chunk) => if !chunk.is_empty() { return Emit(chunk) }
              End => {
                done.val = true
                return End
              }
              Halt(cause) => {
                if !is_cancelled_pull(cause) {
                  done.val = true
                }
                return Halt(cause)
              }
            }
          None =>
            match primary.next() {
              Emit(chunk) => if !chunk.is_empty() { return Emit(chunk) }
              End => {
                done.val = true
                ignore(primary_scope.close_sequential(Succeeded, 5000))
                return End
              }
              Halt(cause) => {
                ignore(
                  primary_scope.close_sequential(
                    cause_to_exit_status(cause),
                    5000,
                  ),
                )
                if cause.has_interrupt() || !cause.all_defects().is_empty() {
                  done.val = true
                  return Halt(recast_non_fail_cause(cause))
                }
                match cause.first_failure() {
                  Some(e) =>
                    match scope.fork() {
                      Ok(fb_scope) =>
                        fallback.val = Some(recover(e).to_pull(fb_scope, group))
                      Err(msg) => {
                        done.val = true
                        return Halt(
                          @Concurrent.Cause::interrupt(UserRequested(msg)),
                        )
                      }
                    }
                  None => {
                    done.val = true
                    return Halt(recast_non_fail_cause(cause))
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
/// Switch to `fallback()` if this stream halts with a typed domain failure.
pub fn[A, E, E2] Stream::or_else(
  self : Stream[A, E],
  fallback : () -> Stream[A, E2],
) -> Stream[A, E2] {
  self.catch_all(_e => fallback())
}

///|
/// Attach an unconditional async finalizer to this stream's `AsyncScope` that executes
/// on normal completion, early `take(n)`, failure, defect, or cancellation.
pub fn[A, E] Stream::ensuring(
  self : Stream[A, E],
  finalizer : async () -> Unit,
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    ignore(
      scope.add_finalizer_or_run("Stream::ensuring", _exit => {
        finalizer()
        Ok(())
      }),
    )
    self.to_pull(scope, group)
  })
}

///|
/// Attach an exit-aware async finalizer receiving `@Concurrent.ExitStatus` to this
/// stream's `AsyncScope`.
pub fn[A, E] Stream::on_exit(
  self : Stream[A, E],
  finalizer : async (@Concurrent.ExitStatus) -> Result[Unit, String],
  resource~ : String = "Stream::on_exit",
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    ignore(scope.add_finalizer_or_run(resource, finalizer))
    self.to_pull(scope, group)
  })
}

///|
/// Split a stream of arbitrary string chunks into logical lines separated by `\n`,
/// `\r`, or `\r\n` (including `\r` and `\n` split across adjacent chunks), flushing
/// any trailing non-empty line on `End`.
pub fn[E] Stream::split_lines(self : Stream[String, E]) -> Stream[String, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let sb = StringBuilder()
    let has_buf : Ref[Bool] = { val: false, }
    let mid_crlf : Ref[Bool] = { val: false, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let lines : Array[String] = []
            for s in chunk {
              let len = s.length()
              if len == 0 {
                continue
              }
              let mut i = 0
              if mid_crlf.val {
                if s[0] == 10 {
                  i = 1
                }
                mid_crlf.val = false
              }
              let mut seg_start = i
              while i < len {
                let cu = s[i]
                if cu == 10 || cu == 13 {
                  if i > seg_start {
                    sb.write_view(s[seg_start:i])
                  }
                  lines.push(sb.to_string())
                  sb.reset()
                  has_buf.val = false
                  if cu == 13 {
                    if i + 1 < len {
                      if s[i + 1] == 10 {
                        i = i + 2
                      } else {
                        i = i + 1
                      }
                    } else {
                      mid_crlf.val = true
                      i = len
                    }
                  } else {
                    i = i + 1
                  }
                  seg_start = i
                } else {
                  i = i + 1
                }
              }
              if seg_start < len {
                sb.write_view(s[seg_start:len])
                has_buf.val = true
              }
            }
            if !lines.is_empty() {
              return Emit(lines)
            }
          }
          End => {
            done.val = true
            if has_buf.val {
              let tail = sb.to_string()
              sb.reset()
              has_buf.val = false
              return Emit([tail])
            }
            return End
          }
          Halt(cause) => {
            // A cancelled pull keeps the partial line for the next pull.
            if !is_cancelled_pull(cause) {
              done.val = true
              sb.reset()
              has_buf.val = false
            }
            return Halt(cause)
          }
        }
      }
    })
  })
}

///|
/// Pull one step from an upstream pump queue while preserving external fiber
/// cancellation as `Interrupted` (instead of turning `@async.Cancelled` into a
/// normal `Success(None)` queue-closed result).
async fn[A, E] pull_queue_outcome(
  up_q : @aqueue.Queue[PullStep[A, E]],
  cancel_label : String,
) -> @Concurrent.Outcome[PullStep[A, E]?, Unit] noraise {
  let res : PullStep[A, E]?? = @async.handle_cancellation(() => Some(up_q.get())) catch {
    _ => Some(None)
  }
  match res {
    Some(s_opt) => @Concurrent.Outcome::Success(s_opt)
    None => @Concurrent.Outcome::Interrupted(UserRequested(cancel_label))
  }
}
