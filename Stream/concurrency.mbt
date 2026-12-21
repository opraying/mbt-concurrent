/// - **Overlay**: raii-async — Concurrent `Stream` fan-out/fan-in, partitioning, racing, broadcasting, and keyed grouping combinators with deterministic `AsyncScope` cleanup.

///|
/// Concurrently map each upstream element `a` to an inner `Stream[B, E]` and merge
/// all inner emissions with bounded concurrency (`max_concurrency`) and bounded output
/// backpressure (`buffer_size`). Every inner stream runs inside its own `AsyncScope`,
/// and early downstream termination, error, or cancellation cancels all in-flight
/// inner streams and awaits their complete teardown.
pub fn[A, B, E] Stream::flat_map_concurrent(
  self : Stream[A, E],
  f : (A) -> Stream[B, E],
  max_concurrency~ : Int32 = 4,
  buffer_size~ : Int32 = 16,
) -> Stream[B, E] {
  let limit = clamp_positive(max_concurrency)
  let cap = clamp_positive(buffer_size)
  Stream::from_pull((scope, group) => {
    let out_q : @aqueue.Queue[MergeMsg[B, E]] = @aqueue.Queue(
      kind=Blocking(cap),
    )
    let stopped : Ref[Bool] = { val: false, }
    let halted : Ref[Bool] = { val: false, }
    let driver = group.spawn(no_wait=true, allow_failure=true, () => {
      let outer_scope = @Async.AsyncScope::new()
      let outer_exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
      let sem = @Async.MultiSemaphore::new(limit)
      let in_flight : Ref[Int32] = { val: 0, }
      let done_cv = @cond_var.Cond()
      let child_tasks : Array[@async.Task[Unit]] = []
      let _ = @async.handle_cancellation(() => {
        @async.with_task_group(inner_group => {
          let run_outer = @async.handle_cancellation(() => {
            let outer_pull = self.to_pull(outer_scope, inner_group)
            let mut outer_loop = true
            while outer_loop {
              if stopped.val || halted.val || @async.is_being_cancelled() {
                outer_exit.val = Interrupted(
                  UserRequested("flat_map_concurrent cancelled"),
                )
                break
              }
              match outer_pull.next() {
                Emit(chunk) =>
                  for item in chunk {
                    if stopped.val || halted.val || @async.is_being_cancelled() {
                      outer_loop = false
                      break
                    }
                    if !sem.acquire(1) ||
                      stopped.val ||
                      halted.val ||
                      @async.is_being_cancelled() {
                      outer_loop = false
                      break
                    }
                    let inner_stream = f(item)
                    in_flight.val = in_flight.val + 1
                    let child_task = inner_group.spawn(
                      no_wait=true,
                      allow_failure=true,
                      () => {
                        let child_scope = @Async.AsyncScope::new()
                        let child_exit : Ref[@Concurrent.ExitStatus] = {
                          val: Succeeded,
                        }
                        let _ = @async.handle_cancellation(() => {
                          @async.with_task_group(cg => {
                            let st = @async.handle_cancellation(() => {
                              let ip = inner_stream.to_pull(child_scope, cg)
                              for ;; {
                                if stopped.val ||
                                  halted.val ||
                                  @async.is_being_cancelled() {
                                  child_exit.val = Interrupted(
                                    UserRequested(
                                      "flat_map_concurrent inner cancelled",
                                    ),
                                  )
                                  break
                                }
                                match ip.next() {
                                  Emit(c) =>
                                    if !c.is_empty() {
                                      let ok = @async.handle_cancellation(() => {
                                        out_q.put(MergeMsg::Chunk(c))
                                        true
                                      }) catch {
                                        _ => Some(false)
                                      }
                                      match ok {
                                        Some(true) => ()
                                        _ => {
                                          child_exit.val = Interrupted(
                                            UserRequested(
                                              "flat_map_concurrent queue closed",
                                            ),
                                          )
                                          break
                                        }
                                      }
                                    }
                                  End => break
                                  Halt(cause) => {
                                    child_exit.val = cause_to_exit_status(cause)
                                    halted.val = true
                                    let _ = @async.handle_cancellation(() => {
                                      out_q.put(MergeMsg::ProducerHalt(cause))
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
                                  message: "flat_map_concurrent inner raised: \{@debug.to_string(err)}",
                                  location: "Stream::flat_map_concurrent",
                                }
                                child_exit.val = Defected(defect)
                                halted.val = true
                                let _ = @async.handle_cancellation(() => {
                                  out_q.put(
                                    MergeMsg::ProducerHalt(
                                      @Concurrent.Cause::die(defect),
                                    ),
                                  )
                                }) catch {
                                  _ => None
                                }
                                Some(())
                              }
                            }
                            if st is None {
                              child_exit.val = Interrupted(
                                UserRequested(
                                  "flat_map_concurrent inner cancelled",
                                ),
                              )
                            }
                            ignore(
                              child_scope.close_sequential(child_exit.val, 5000),
                            )
                          })
                        }) catch {
                          _ => None
                        }
                        if !child_scope.is_closed() {
                          ignore(
                            child_scope.close_sequential(child_exit.val, 5000),
                          )
                        }
                        sem.release(1)
                        in_flight.val = in_flight.val - 1
                        if in_flight.val <= 0 || halted.val {
                          done_cv.broadcast()
                        }
                      },
                    )
                    child_tasks.push(child_task)
                  }
                End => outer_loop = false
                Halt(cause) => {
                  outer_exit.val = cause_to_exit_status(cause)
                  halted.val = true
                  let _ = @async.handle_cancellation(() => {
                    out_q.put(MergeMsg::ProducerHalt(cause))
                  }) catch {
                    _ => None
                  }
                  outer_loop = false
                }
              }
            }
            while in_flight.val > 0 &&
                  !stopped.val &&
                  !halted.val &&
                  !@async.is_being_cancelled() {
              let waited = @async.handle_cancellation(() => done_cv.wait()) catch {
                _ => None
              }
              if waited is None {
                break
              }
            }
            if !stopped.val && !halted.val && !@async.is_being_cancelled() {
              let _ = @async.handle_cancellation(() => {
                out_q.put(MergeMsg::ProducerDone)
              }) catch {
                _ => None
              }
            }
          }) catch {
            err => {
              let defect : @Concurrent.Defect = {
                message: "flat_map_concurrent driver raised: \{@debug.to_string(err)}",
                location: "Stream::flat_map_concurrent",
              }
              outer_exit.val = Defected(defect)
              halted.val = true
              let _ = @async.handle_cancellation(() => {
                out_q.put(
                  MergeMsg::ProducerHalt(@Concurrent.Cause::die(defect)),
                )
              }) catch {
                _ => None
              }
              Some(())
            }
          }
          if run_outer is None {
            outer_exit.val = Interrupted(
              UserRequested("flat_map_concurrent driver cancelled"),
            )
          }
          for ct in child_tasks {
            ct.cancel()
          }
          for ct in child_tasks {
            @async.protect_from_cancel(() => ignore(ct.wait())) catch {
              _ => ()
            }
          }
          ignore(outer_scope.close_sequential(outer_exit.val, 5000))
        })
      }) catch {
        _ => None
      }
      if !outer_scope.is_closed() {
        ignore(outer_scope.close_sequential(outer_exit.val, 5000))
      }
    })
    let shutdown_driver : async (@Concurrent.ExitStatus) -> Result[Unit, String] = _exit => {
      stopped.val = true
      out_q.close(clear=true)
      driver.cancel()
      @async.protect_from_cancel(() => ignore(driver.wait())) catch {
        _ => ()
      }
      Ok(())
    }
    ignore(
      scope.add_finalizer_or_run("Stream::flat_map_concurrent", shutdown_driver),
    )
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        let mut msg_opt : MergeMsg[B, E]? = None
        let mut closed = false
        let st = @async.handle_cancellation(() => msg_opt = Some(out_q.get())) catch {
          _ => {
            closed = true
            Some(())
          }
        }
        if st is None {
          done.val = true
          return Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("flat_map_concurrent consumer cancelled"),
            ),
          )
        }
        if closed {
          done.val = true
          return End
        }
        match msg_opt {
          Some(Chunk(c)) => return Emit(c)
          Some(ProducerDone) | None => {
            done.val = true
            return End
          }
          Some(ProducerHalt(cause)) => {
            done.val = true
            stopped.val = true
            out_q.close(clear=true)
            driver.cancel()
            @async.protect_from_cancel(() => ignore(driver.wait())) catch {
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
/// Concurrently merge `self` and `other` into a unified `Stream[C, E]` by mapping
/// left elements with `left` and right elements with `right`.
pub fn[A, B, C, E] Stream::merge_with(
  self : Stream[A, E],
  other : Stream[B, E],
  left : (A) -> C,
  right : (B) -> C,
  buffer_size~ : Int32 = 16,
) -> Stream[C, E] {
  self.map(left).merge(other.map(right), buffer_size~)
}

///|
/// Pull elements from `self` (`true`) or `other` (`false`) according to booleans
/// emitted by `selector`. When one branch terminates, drains the remaining branch
/// until `selector` or both branches complete.
pub fn[A, E] Stream::interleave_with(
  self : Stream[A, E],
  other : Stream[A, E],
  selector : Stream[Bool, E],
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let left_pull = self.to_pull(scope, group)
    let right_pull = other.to_pull(scope, group)
    let sel_pull = selector.to_pull(scope, group)
    let l_buf : Ref[Array[A]] = { val: [], }
    let l_idx : Ref[Int32] = { val: 0, }
    let l_done : Ref[Bool] = { val: false, }
    let r_buf : Ref[Array[A]] = { val: [], }
    let r_idx : Ref[Int32] = { val: 0, }
    let r_done : Ref[Bool] = { val: false, }
    let s_buf : Ref[Array[Bool]] = { val: [], }
    let s_idx : Ref[Int32] = { val: 0, }
    let done : Ref[Bool] = { val: false, }
    let next_from_left = async fn() -> PullStep[A, E] noraise {
      for ;; {
        if l_idx.val < l_buf.val.length() {
          let x = l_buf.val[l_idx.val]
          l_idx.val = l_idx.val + 1
          return Emit([x])
        }
        if l_done.val {
          return End
        }
        match left_pull.next() {
          Emit(c) => {
            l_buf.val = c
            l_idx.val = 0
          }
          End => {
            l_done.val = true
            return End
          }
          Halt(cause) => return Halt(cause)
        }
      }
    }
    let next_from_right = async fn() -> PullStep[A, E] noraise {
      for ;; {
        if r_idx.val < r_buf.val.length() {
          let x = r_buf.val[r_idx.val]
          r_idx.val = r_idx.val + 1
          return Emit([x])
        }
        if r_done.val {
          return End
        }
        match right_pull.next() {
          Emit(c) => {
            r_buf.val = c
            r_idx.val = 0
          }
          End => {
            r_done.val = true
            return End
          }
          Halt(cause) => return Halt(cause)
        }
      }
    }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        if l_done.val && r_done.val {
          done.val = true
          return End
        }
        if l_done.val {
          match next_from_right() {
            Emit(c) => return Emit(c)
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
        if r_done.val {
          match next_from_left() {
            Emit(c) => return Emit(c)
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
        // Pull next selector bool
        if s_idx.val >= s_buf.val.length() {
          match sel_pull.next() {
            Emit(c) => {
              s_buf.val = c
              s_idx.val = 0
              continue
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
        let choose_left = s_buf.val[s_idx.val]
        s_idx.val = s_idx.val + 1
        if choose_left {
          match next_from_left() {
            Emit(c) => return Emit(c)
            End => ()
            Halt(cause) => {
              if !is_cancelled_pull(cause) {
                done.val = true
              }
              return Halt(cause)
            }
          }
        } else {
          match next_from_right() {
            Emit(c) => return Emit(c)
            End => ()
            Halt(cause) => {
              if !is_cancelled_pull(cause) {
                done.val = true
              }
              return Halt(cause)
            }
          }
        }
      }
    })
  })
}

///|
/// Race `self` and `other` concurrently: whichever stream emits the first non-empty
/// chunk wins, and the losing stream is cancelled and finalized immediately.
pub fn[A, E] Stream::race(
  self : Stream[A, E],
  other : Stream[A, E],
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let first_q : @aqueue.Queue[(Int32, PullStep[A, E])] = @aqueue.Queue(
      kind=Blocking(2),
    )
    let q0 : @aqueue.Queue[PullStep[A, E]] = @aqueue.Queue(kind=Blocking(16))
    let q1 : @aqueue.Queue[PullStep[A, E]] = @aqueue.Queue(kind=Blocking(16))
    let won0 : @Async.Deferred[Bool, Unit] = @Async.Deferred::new()
    let won1 : @Async.Deferred[Bool, Unit] = @Async.Deferred::new()
    let stopped : Ref[Bool] = { val: false, }
    let spawn_racer = fn(
      side : Int32,
      src : Stream[A, E],
      won : @Async.Deferred[Bool, Unit],
      out_q : @aqueue.Queue[PullStep[A, E]],
    ) -> @async.Task[Unit] {
      group.spawn(no_wait=true, allow_failure=true, () => {
        let prod_scope = @Async.AsyncScope::new()
        let prod_exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
        let _ = @async.handle_cancellation(() => {
          @async.with_task_group(up_group => {
            let inner = @async.handle_cancellation(() => {
              let up_pull = src.to_pull(prod_scope, up_group)
              // Pull first meaningful step (skipping empty chunks)
              let mut first_step : PullStep[A, E] = End
              for ;; {
                if stopped.val || @async.is_being_cancelled() {
                  prod_exit.val = Interrupted(
                    UserRequested("Stream::race racer cancelled"),
                  )
                  return
                }
                match up_pull.next() {
                  Emit(c) =>
                    if !c.is_empty() {
                      first_step = Emit(c)
                      break
                    }
                  End => {
                    first_step = End
                    break
                  }
                  Halt(cause) => {
                    prod_exit.val = cause_to_exit_status(cause)
                    first_step = Halt(cause)
                    break
                  }
                }
              }
              let sent = @async.handle_cancellation(() => {
                first_q.put((side, first_step))
                true
              }) catch {
                _ => Some(false)
              }
              match (sent, first_step) {
                (Some(true), Emit(_)) =>
                  // Wait to see if we won the race
                  match won.wait() {
                    ExitSuccess(true) =>
                      for ;; {
                        if stopped.val || @async.is_being_cancelled() {
                          prod_exit.val = Interrupted(
                            UserRequested("Stream::race winner cancelled"),
                          )
                          break
                        }
                        match up_pull.next() {
                          Emit(chunk) =>
                            if !chunk.is_empty() {
                              let ok = @async.handle_cancellation(() => {
                                out_q.put(Emit(chunk))
                                true
                              }) catch {
                                _ => Some(false)
                              }
                              match ok {
                                Some(true) => ()
                                _ => break
                              }
                            }
                          End => {
                            let _ = @async.handle_cancellation(() => {
                              out_q.put(End)
                            }) catch {
                              _ => None
                            }
                            break
                          }
                          Halt(cause) => {
                            prod_exit.val = cause_to_exit_status(cause)
                            let _ = @async.handle_cancellation(() => {
                              out_q.put(Halt(cause))
                            }) catch {
                              _ => None
                            }
                            break
                          }
                        }
                      }
                    _ =>
                      prod_exit.val = Interrupted(
                        Superseded("Stream::race lost"),
                      )
                  }
                _ => ()
              }
            }) catch {
              err => {
                let defect : @Concurrent.Defect = {
                  message: "Stream::race racer raised: \{@debug.to_string(err)}",
                  location: "Stream::race",
                }
                prod_exit.val = Defected(defect)
                let _ = @async.handle_cancellation(() => {
                  first_q.put((side, Halt(@Concurrent.Cause::die(defect))))
                }) catch {
                  _ => None
                }
                Some(())
              }
            }
            if inner is None {
              prod_exit.val = Interrupted(
                UserRequested("Stream::race racer cancelled"),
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
    }
    let t0 = spawn_racer(0, self, won0, q0)
    let t1 = spawn_racer(1, other, won1, q1)
    ignore(
      scope.add_finalizer_or_run("Stream::race", _exit => {
        stopped.val = true
        ignore(won0.succeed(false))
        ignore(won1.succeed(false))
        first_q.close(clear=true)
        q0.close(clear=true)
        q1.close(clear=true)
        t0.cancel()
        t1.cancel()
        @async.protect_from_cancel(() => {
          ignore(t0.wait())
          ignore(t1.wait())
        }) catch {
          _ => ()
        }
        Ok(())
      }),
    )
    let winner : Ref[Int32] = { val: -1, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      if winner.val == -1 {
        let mut ended_count = 0
        let mut first_halt : @Concurrent.Cause[E]? = None
        while ended_count < 2 {
          let mut ev_opt : (Int32, PullStep[A, E])? = None
          let mut closed = false
          let st = @async.handle_cancellation(() => ev_opt = Some(first_q.get())) catch {
            _ => {
              closed = true
              Some(())
            }
          }
          if st is None {
            done.val = true
            return Halt(
              @Concurrent.Cause::interrupt(
                UserRequested("Stream::race consumer cancelled"),
              ),
            )
          }
          if closed {
            done.val = true
            return End
          }
          match ev_opt {
            Some((side, Emit(chunk))) => {
              winner.val = side
              if side == 0 {
                ignore(won0.succeed(true))
                ignore(won1.succeed(false))
                q1.close(clear=true)
                t1.cancel()
                @async.protect_from_cancel(() => ignore(t1.wait())) catch {
                  _ => ()
                }
              } else {
                ignore(won1.succeed(true))
                ignore(won0.succeed(false))
                q0.close(clear=true)
                t0.cancel()
                @async.protect_from_cancel(() => ignore(t0.wait())) catch {
                  _ => ()
                }
              }
              return Emit(chunk)
            }
            Some((side, End)) => {
              ended_count = ended_count + 1
              if side == 0 {
                ignore(won0.succeed(false))
              } else {
                ignore(won1.succeed(false))
              }
            }
            Some((side, Halt(cause))) => {
              ended_count = ended_count + 1
              if first_halt is None {
                first_halt = Some(cause)
              }
              if side == 0 {
                ignore(won0.succeed(false))
              } else {
                ignore(won1.succeed(false))
              }
            }
            None => {
              done.val = true
              return End
            }
          }
        }
        done.val = true
        match first_halt {
          Some(c) => return Halt(c)
          None => return End
        }
      }
      let win_q = if winner.val == 0 { q0 } else { q1 }
      let mut step_opt : PullStep[A, E]? = None
      let mut closed = false
      let st = @async.handle_cancellation(() => step_opt = Some(win_q.get())) catch {
        _ => {
          closed = true
          Some(())
        }
      }
      if st is None {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("Stream::race consumer cancelled"),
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
        Some(Halt(cause)) => {
          done.val = true
          Halt(cause)
        }
      }
    })
  })
}

///|
/// Fork a single producer of `self` bound to `scope` and `group` and broadcast
/// every emitted chunk to `n` independent subscriber `Stream[A, E]`s backed by
/// bounded queues (`buffer_size`). Closing `scope` cancels the producer and
/// finalizes all upstream resources.
#alias(broadcast_n)
pub async fn[A, E] Stream::broadcast(
  self : Stream[A, E],
  n : Int32,
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
  buffer_size~ : Int32 = 16,
) -> Array[Stream[A, E]] noraise {
  if n <= 0 {
    return []
  }
  if scope.is_closed() {
    let halted : Array[Stream[A, E]] = []
    for _ in 0..<n {
      halted.push(
        Stream::fail_cause(
          @Concurrent.Cause::die({
            message: "cannot broadcast: async scope already closed",
            location: "Stream::broadcast",
          }),
        ),
      )
    }
    return halted
  }
  let cap = clamp_positive(buffer_size)
  let queues : Array[@aqueue.Queue[PullStep[A, E]]] = []
  let sub_closed : Array[Ref[Bool]] = []
  for _ in 0..<n {
    queues.push(@aqueue.Queue(kind=Blocking(cap)))
    sub_closed.push({ val: false, })
  }
  let stopped : Ref[Bool] = { val: false, }
  let producer = group.spawn(no_wait=true, allow_failure=true, () => {
    let prod_scope = @Async.AsyncScope::new()
    let prod_exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
    let _ = @async.handle_cancellation(() => {
      @async.with_task_group(up_group => {
        let inner = @async.handle_cancellation(() => {
          let up = self.to_pull(prod_scope, up_group)
          for ;; {
            if stopped.val || @async.is_being_cancelled() {
              prod_exit.val = Interrupted(
                UserRequested("Stream::broadcast cancelled"),
              )
              break
            }
            match up.next() {
              Emit(chunk) =>
                if !chunk.is_empty() {
                  let mut any_open = false
                  for i in 0..<n {
                    if !sub_closed[i].val {
                      let ok = @async.handle_cancellation(() => {
                        queues[i].put(Emit(chunk))
                        true
                      }) catch {
                        _ => Some(false)
                      }
                      match ok {
                        Some(true) => any_open = true
                        _ => sub_closed[i].val = true
                      }
                    }
                  }
                  if !any_open {
                    prod_exit.val = Interrupted(
                      UserRequested("Stream::broadcast all subscribers closed"),
                    )
                    break
                  }
                }
              End => {
                for i in 0..<n {
                  if !sub_closed[i].val {
                    let _ = @async.handle_cancellation(() => queues[i].put(End)) catch {
                      _ => None
                    }
                  }
                }
                break
              }
              Halt(cause) => {
                prod_exit.val = cause_to_exit_status(cause)
                for i in 0..<n {
                  if !sub_closed[i].val {
                    let _ = @async.handle_cancellation(() => {
                      queues[i].put(Halt(cause))
                    }) catch {
                      _ => None
                    }
                  }
                }
                break
              }
            }
          }
        }) catch {
          err => {
            let defect : @Concurrent.Defect = {
              message: "Stream::broadcast producer raised: \{@debug.to_string(err)}",
              location: "Stream::broadcast",
            }
            prod_exit.val = Defected(defect)
            for i in 0..<n {
              if !sub_closed[i].val {
                let _ = @async.handle_cancellation(() => {
                  queues[i].put(Halt(@Concurrent.Cause::die(defect)))
                }) catch {
                  _ => None
                }
              }
            }
            Some(())
          }
        }
        if inner is None {
          prod_exit.val = Interrupted(
            UserRequested("Stream::broadcast producer cancelled"),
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
    scope.add_finalizer_or_run("Stream::broadcast", _exit => {
      stopped.val = true
      for i in 0..<n {
        sub_closed[i].val = true
        queues[i].close(clear=true)
      }
      producer.cancel()
      @async.protect_from_cancel(() => ignore(producer.wait())) catch {
        _ => ()
      }
      Ok(())
    }),
  )
  let out : Array[Stream[A, E]] = []
  for i in 0..<n {
    let q = queues[i]
    let closed_flag = sub_closed[i]
    let s = Stream::from_pull((sub_scope, _sub_group) => {
      ignore(
        sub_scope.add_finalizer_or_run("Stream::broadcast.sub", _exit => {
          closed_flag.val = true
          q.close(clear=true)
          Ok(())
        }),
      )
      let done : Ref[Bool] = { val: false, }
      Pull::new(() => {
        if done.val {
          return End
        }
        let mut step_opt : PullStep[A, E]? = None
        let mut closed = false
        let st = @async.handle_cancellation(() => step_opt = Some(q.get())) catch {
          _ => {
            closed = true
            Some(())
          }
        }
        if st is None {
          done.val = true
          return Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("Stream::broadcast subscriber cancelled"),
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
          Some(Halt(cause)) => {
            done.val = true
            Halt(cause)
          }
        }
      })
    })
    out.push(s)
  }
  out
}

///|
/// Fork a single producer of `self` bound to `scope` and `group` and route each
/// element `x` to partition `((decide(x) % n) + n) % n` across `n` output streams.
pub async fn[A, E] Stream::distributed_with(
  self : Stream[A, E],
  n : Int32,
  decide : (A) -> Int32,
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
  buffer_size~ : Int32 = 16,
) -> Array[Stream[A, E]] noraise {
  if n <= 0 {
    return []
  }
  if scope.is_closed() {
    let halted : Array[Stream[A, E]] = []
    for _ in 0..<n {
      halted.push(
        Stream::fail_cause(
          @Concurrent.Cause::die({
            message: "cannot distribute: async scope already closed",
            location: "Stream::distributed_with",
          }),
        ),
      )
    }
    return halted
  }
  let cap = clamp_positive(buffer_size)
  let queues : Array[@aqueue.Queue[PullStep[A, E]]] = []
  let sub_closed : Array[Ref[Bool]] = []
  for _ in 0..<n {
    queues.push(@aqueue.Queue(kind=Blocking(cap)))
    sub_closed.push({ val: false, })
  }
  let stopped : Ref[Bool] = { val: false, }
  let producer = group.spawn(no_wait=true, allow_failure=true, () => {
    let prod_scope = @Async.AsyncScope::new()
    let prod_exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
    let _ = @async.handle_cancellation(() => {
      @async.with_task_group(up_group => {
        let inner = @async.handle_cancellation(() => {
          let up = self.to_pull(prod_scope, up_group)
          for ;; {
            if stopped.val || @async.is_being_cancelled() {
              prod_exit.val = Interrupted(
                UserRequested("Stream::distributed_with cancelled"),
              )
              break
            }
            match up.next() {
              Emit(chunk) =>
                if !chunk.is_empty() {
                  let buckets : Array[Array[A]] = []
                  for _ in 0..<n {
                    buckets.push([])
                  }
                  for x in chunk {
                    let raw = decide(x)
                    let idx = (raw % n + n) % n
                    buckets[idx].push(x)
                  }
                  let mut all_closed = true
                  for i in 0..<n {
                    if !sub_closed[i].val {
                      all_closed = false
                      if !buckets[i].is_empty() {
                        let ok = @async.handle_cancellation(() => {
                          queues[i].put(Emit(buckets[i]))
                          true
                        }) catch {
                          _ => Some(false)
                        }
                        match ok {
                          Some(true) => ()
                          _ => sub_closed[i].val = true
                        }
                      }
                    }
                  }
                  if all_closed {
                    prod_exit.val = Interrupted(
                      UserRequested(
                        "Stream::distributed_with all partitions closed",
                      ),
                    )
                    break
                  }
                }
              End => {
                for i in 0..<n {
                  if !sub_closed[i].val {
                    let _ = @async.handle_cancellation(() => queues[i].put(End)) catch {
                      _ => None
                    }
                  }
                }
                break
              }
              Halt(cause) => {
                prod_exit.val = cause_to_exit_status(cause)
                for i in 0..<n {
                  if !sub_closed[i].val {
                    let _ = @async.handle_cancellation(() => {
                      queues[i].put(Halt(cause))
                    }) catch {
                      _ => None
                    }
                  }
                }
                break
              }
            }
          }
        }) catch {
          err => {
            let defect : @Concurrent.Defect = {
              message: "Stream::distributed_with producer raised: \{@debug.to_string(err)}",
              location: "Stream::distributed_with",
            }
            prod_exit.val = Defected(defect)
            for i in 0..<n {
              if !sub_closed[i].val {
                let _ = @async.handle_cancellation(() => {
                  queues[i].put(Halt(@Concurrent.Cause::die(defect)))
                }) catch {
                  _ => None
                }
              }
            }
            Some(())
          }
        }
        if inner is None {
          prod_exit.val = Interrupted(
            UserRequested("Stream::distributed_with cancelled"),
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
    scope.add_finalizer_or_run("Stream::distributed_with", _exit => {
      stopped.val = true
      for i in 0..<n {
        sub_closed[i].val = true
        queues[i].close(clear=true)
      }
      producer.cancel()
      @async.protect_from_cancel(() => ignore(producer.wait())) catch {
        _ => ()
      }
      Ok(())
    }),
  )
  let out : Array[Stream[A, E]] = []
  for i in 0..<n {
    let q = queues[i]
    let closed_flag = sub_closed[i]
    let s = Stream::from_pull((sub_scope, _sub_group) => {
      ignore(
        sub_scope.add_finalizer_or_run("Stream::distributed_with.sub", _exit => {
          closed_flag.val = true
          q.close(clear=true)
          Ok(())
        }),
      )
      let done : Ref[Bool] = { val: false, }
      Pull::new(() => {
        if done.val {
          return End
        }
        let mut step_opt : PullStep[A, E]? = None
        let mut closed = false
        let st = @async.handle_cancellation(() => step_opt = Some(q.get())) catch {
          _ => {
            closed = true
            Some(())
          }
        }
        if st is None {
          done.val = true
          return Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("Stream::distributed_with consumer cancelled"),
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
          Some(Halt(cause)) => {
            done.val = true
            Halt(cause)
          }
        }
      })
    })
    out.push(s)
  }
  out
}

///|
/// Partition `self` into a pair `(matching, non_matching)` of independent scoped
/// streams using `predicate`. Elements where `predicate(x)` is `true` route to the
/// first stream and `false` to the second.
pub async fn[A, E] Stream::partition(
  self : Stream[A, E],
  predicate : (A) -> Bool,
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
  buffer_size~ : Int32 = 16,
) -> (Stream[A, E], Stream[A, E]) noraise {
  let parts = self.distributed_with(
    2,
    x => if predicate(x) { 0 } else { 1 },
    scope,
    group,
    buffer_size~,
  )
  (parts[0], parts[1])
}

///|
/// Demultiplex `self` by key `key_fn(a)`, spawning a scoped substream handler
/// `f(k, group_stream)` per distinct key and concurrently merging all handler
/// outputs into the returned `Stream[B, E]`.
pub fn[A, K : Eq + Hash, B, E] Stream::group_by_key(
  self : Stream[A, E],
  key_fn : (A) -> K,
  f : (K, Stream[A, E]) -> Stream[B, E],
  buffer_size~ : Int32 = 16,
) -> Stream[B, E] {
  let cap = clamp_positive(buffer_size)
  Stream::from_pull((scope, group) => {
    let out_q : @aqueue.Queue[MergeMsg[B, E]] = @aqueue.Queue(
      kind=Blocking(cap),
    )
    let stopped : Ref[Bool] = { val: false, }
    let halted : Ref[Bool] = { val: false, }
    let driver = group.spawn(no_wait=true, allow_failure=true, () => {
      let outer_scope = @Async.AsyncScope::new()
      let outer_exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
      let groups : Map[K, (@aqueue.Queue[PullStep[A, E]], Ref[Bool])] = Map([])
      let in_flight : Ref[Int32] = { val: 0, }
      let done_cv = @cond_var.Cond()
      let child_tasks : Array[@async.Task[Unit]] = []
      let _ = @async.handle_cancellation(() => {
        @async.with_task_group(inner_group => {
          let run_outer = @async.handle_cancellation(() => {
            let outer_pull = self.to_pull(outer_scope, inner_group)
            let mut outer_loop = true
            while outer_loop {
              if stopped.val || halted.val || @async.is_being_cancelled() {
                outer_exit.val = Interrupted(
                  UserRequested("Stream::group_by_key cancelled"),
                )
                break
              }
              match outer_pull.next() {
                Emit(chunk) =>
                  for x in chunk {
                    if stopped.val || halted.val || @async.is_being_cancelled() {
                      outer_loop = false
                      break
                    }
                    let k = key_fn(x)
                    let (kq, k_closed) = match groups.get(k) {
                      Some(pair) => pair
                      None => {
                        let new_q : @aqueue.Queue[PullStep[A, E]] = @aqueue.Queue(
                          kind=Blocking(cap),
                        )
                        let new_closed : Ref[Bool] = { val: false, }
                        groups.set(k, (new_q, new_closed))
                        let key_stream : Stream[A, E] = Stream::from_pull((
                          ks_scope,
                          _ks_group,
                        ) => {
                          ignore(
                            ks_scope.add_finalizer_or_run(
                              "Stream::group_by_key.key",
                              _exit => {
                                new_closed.val = true
                                new_q.close(clear=true)
                                Ok(())
                              },
                            ),
                          )
                          let k_done : Ref[Bool] = { val: false, }
                          Pull::new(() => {
                            if k_done.val {
                              return End
                            }
                            let mut s_opt : PullStep[A, E]? = None
                            let mut cl = false
                            let st = @async.handle_cancellation(() => {
                              s_opt = Some(new_q.get())
                            }) catch {
                              _ => {
                                cl = true
                                Some(())
                              }
                            }
                            if st is None {
                              k_done.val = true
                              return Halt(
                                @Concurrent.Cause::interrupt(
                                  UserRequested(
                                    "Stream::group_by_key key cancelled",
                                  ),
                                ),
                              )
                            }
                            if cl {
                              k_done.val = true
                              return End
                            }
                            match s_opt {
                              Some(Emit(c)) => Emit(c)
                              Some(End) | None => {
                                k_done.val = true
                                End
                              }
                              Some(Halt(cause)) => {
                                k_done.val = true
                                Halt(cause)
                              }
                            }
                          })
                        })
                        let handler_stream = f(k, key_stream)
                        in_flight.val = in_flight.val + 1
                        let ct = inner_group.spawn(
                          no_wait=true,
                          allow_failure=true,
                          () => {
                            let child_scope = @Async.AsyncScope::new()
                            let child_exit : Ref[@Concurrent.ExitStatus] = {
                              val: Succeeded,
                            }
                            let _ = @async.handle_cancellation(() => {
                              @async.with_task_group(cg => {
                                let st = @async.handle_cancellation(() => {
                                  let hp = handler_stream.to_pull(
                                    child_scope, cg,
                                  )
                                  for ;; {
                                    if stopped.val ||
                                      halted.val ||
                                      @async.is_being_cancelled() {
                                      child_exit.val = Interrupted(
                                        UserRequested(
                                          "Stream::group_by_key handler cancelled",
                                        ),
                                      )
                                      break
                                    }
                                    match hp.next() {
                                      Emit(c) =>
                                        if !c.is_empty() {
                                          let ok = @async.handle_cancellation(() => {
                                            out_q.put(MergeMsg::Chunk(c))
                                            true
                                          }) catch {
                                            _ => Some(false)
                                          }
                                          match ok {
                                            Some(true) => ()
                                            _ => {
                                              child_exit.val = Interrupted(
                                                UserRequested(
                                                  "Stream::group_by_key output closed",
                                                ),
                                              )
                                              break
                                            }
                                          }
                                        }
                                      End => break
                                      Halt(cause) => {
                                        child_exit.val = cause_to_exit_status(
                                          cause,
                                        )
                                        halted.val = true
                                        let _ = @async.handle_cancellation(() => {
                                          out_q.put(
                                            MergeMsg::ProducerHalt(cause),
                                          )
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
                                      message: "Stream::group_by_key handler raised: \{@debug.to_string(err)}",
                                      location: "Stream::group_by_key",
                                    }
                                    child_exit.val = Defected(defect)
                                    halted.val = true
                                    let _ = @async.handle_cancellation(() => {
                                      out_q.put(
                                        MergeMsg::ProducerHalt(
                                          @Concurrent.Cause::die(defect),
                                        ),
                                      )
                                    }) catch {
                                      _ => None
                                    }
                                    Some(())
                                  }
                                }
                                if st is None {
                                  child_exit.val = Interrupted(
                                    UserRequested(
                                      "Stream::group_by_key handler cancelled",
                                    ),
                                  )
                                }
                                ignore(
                                  child_scope.close_sequential(
                                    child_exit.val,
                                    5000,
                                  ),
                                )
                              })
                            }) catch {
                              _ => None
                            }
                            if !child_scope.is_closed() {
                              ignore(
                                child_scope.close_sequential(
                                  child_exit.val,
                                  5000,
                                ),
                              )
                            }
                            new_closed.val = true
                            new_q.close(clear=true)
                            in_flight.val = in_flight.val - 1
                            if in_flight.val <= 0 || halted.val {
                              done_cv.broadcast()
                            }
                          },
                        )
                        child_tasks.push(ct)
                        (new_q, new_closed)
                      }
                    }
                    if !k_closed.val {
                      let ok = @async.handle_cancellation(() => {
                        kq.put(Emit([x]))
                        true
                      }) catch {
                        _ => Some(false)
                      }
                      match ok {
                        Some(true) => ()
                        _ => k_closed.val = true
                      }
                    }
                  }
                End => {
                  for _, pair in groups {
                    let (kq, k_closed) = pair
                    if !k_closed.val {
                      let _ = @async.handle_cancellation(() => kq.put(End)) catch {
                        _ => None
                      }
                    }
                  }
                  outer_loop = false
                }
                Halt(cause) => {
                  outer_exit.val = cause_to_exit_status(cause)
                  halted.val = true
                  let _ = @async.handle_cancellation(() => {
                    out_q.put(MergeMsg::ProducerHalt(cause))
                  }) catch {
                    _ => None
                  }
                  outer_loop = false
                }
              }
            }
            while in_flight.val > 0 &&
                  !stopped.val &&
                  !halted.val &&
                  !@async.is_being_cancelled() {
              let waited = @async.handle_cancellation(() => done_cv.wait()) catch {
                _ => None
              }
              if waited is None {
                break
              }
            }
            if !stopped.val && !halted.val && !@async.is_being_cancelled() {
              let _ = @async.handle_cancellation(() => {
                out_q.put(MergeMsg::ProducerDone)
              }) catch {
                _ => None
              }
            }
          }) catch {
            err => {
              let defect : @Concurrent.Defect = {
                message: "Stream::group_by_key driver raised: \{@debug.to_string(err)}",
                location: "Stream::group_by_key",
              }
              outer_exit.val = Defected(defect)
              halted.val = true
              let _ = @async.handle_cancellation(() => {
                out_q.put(
                  MergeMsg::ProducerHalt(@Concurrent.Cause::die(defect)),
                )
              }) catch {
                _ => None
              }
              Some(())
            }
          }
          if run_outer is None {
            outer_exit.val = Interrupted(
              UserRequested("Stream::group_by_key driver cancelled"),
            )
          }
          for _, pair in groups {
            let (kq, k_closed) = pair
            k_closed.val = true
            kq.close(clear=true)
          }
          for ct in child_tasks {
            ct.cancel()
          }
          for ct in child_tasks {
            @async.protect_from_cancel(() => ignore(ct.wait())) catch {
              _ => ()
            }
          }
          ignore(outer_scope.close_sequential(outer_exit.val, 5000))
        })
      }) catch {
        _ => None
      }
      if !outer_scope.is_closed() {
        ignore(outer_scope.close_sequential(outer_exit.val, 5000))
      }
    })
    ignore(
      scope.add_finalizer_or_run("Stream::group_by_key", _exit => {
        stopped.val = true
        out_q.close(clear=true)
        driver.cancel()
        @async.protect_from_cancel(() => ignore(driver.wait())) catch {
          _ => ()
        }
        Ok(())
      }),
    )
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        let mut msg_opt : MergeMsg[B, E]? = None
        let mut closed = false
        let st = @async.handle_cancellation(() => msg_opt = Some(out_q.get())) catch {
          _ => {
            closed = true
            Some(())
          }
        }
        if st is None {
          done.val = true
          return Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("Stream::group_by_key consumer cancelled"),
            ),
          )
        }
        if closed {
          done.val = true
          return End
        }
        match msg_opt {
          Some(Chunk(c)) => return Emit(c)
          Some(ProducerDone) | None => {
            done.val = true
            return End
          }
          Some(ProducerHalt(cause)) => {
            done.val = true
            stopped.val = true
            out_q.close(clear=true)
            driver.cancel()
            @async.protect_from_cancel(() => ignore(driver.wait())) catch {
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
/// Group consecutive elements sharing the same key under `key_fn` into `(key, group)`
/// pairs, flushing each group as soon as the key changes or the stream ends.
pub fn[A, K : Eq, E] Stream::group_adjacent_by(
  self : Stream[A, E],
  key_fn : (A) -> K,
) -> Stream[(K, Array[A]), E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let cur_key : Ref[K?] = { val: None, }
    let cur_items : Ref[Array[A]] = { val: [], }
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
            let emitted : Array[(K, Array[A])] = []
            for x in chunk {
              let k = key_fn(x)
              match cur_key.val {
                Some(ck) =>
                  if ck == k {
                    cur_items.val.push(x)
                  } else {
                    emitted.push((ck, cur_items.val))
                    cur_key.val = Some(k)
                    cur_items.val = [x]
                  }
                None => {
                  cur_key.val = Some(k)
                  cur_items.val = [x]
                }
              }
            }
            if !emitted.is_empty() {
              return Emit(emitted)
            }
          }
          End => {
            done.val = true
            match cur_key.val {
              Some(ck) => {
                let items = cur_items.val
                cur_key.val = None
                cur_items.val = []
                return Emit([(ck, items)])
              }
              None => return End
            }
          }
          Halt(cause) => {
            done.val = true
            match cur_key.val {
              Some(ck) if !is_cancelled_pull(cause) => {
                let items = cur_items.val
                cur_key.val = None
                cur_items.val = []
                pending_halt.val = Some(cause)
                return Emit([(ck, items)])
              }
              _ => {
                cur_key.val = None
                cur_items.val = []
                return Halt(cause)
              }
            }
          }
        }
      }
    })
  })
}
