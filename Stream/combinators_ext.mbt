/// - **Overlay**: raii-async — Extended `Stream` combinators: buffering, chunking, windowing, zipping, stateful async folds, timeouts, interruption, schedule retry/pacing, error refinement, and sink transduction.

///|
priv enum ZipLatestMsg[A, B, E] {
  LeftVal(A)
  RightVal(B)
  LeftEnd
  RightEnd
  SideHalt(@Concurrent.Cause[E])
}

///|
/// Decouple upstream production from downstream consumption through a scoped
/// `@State.Queue[A, E]` configured with `capacity` and `strategy` (`Bounded`,
/// `Unbounded`, `Dropping`, or `Sliding`). Closing the stream's `AsyncScope`
/// shuts down the queue, cancels the producer, and awaits full cleanup.
pub fn[A, E] Stream::buffer(
  self : Stream[A, E],
  capacity : Int32,
  strategy~ : @State.QueueStrategy = Bounded,
) -> Stream[A, E] {
  let cap = clamp_positive(capacity)
  Stream::from_pull((scope, group) => {
    let q : @State.Queue[A, E] = match strategy {
      Bounded => @State.Queue::bounded(cap)
      Unbounded => @State.Queue::unbounded()
      Dropping => @State.Queue::dropping(cap)
      Sliding => @State.Queue::sliding(cap)
    }
    let enq = q.as_enqueue()
    let deq = q.as_dequeue()
    let stopped : Ref[Bool] = { val: false, }
    let task = group.spawn(no_wait=true, allow_failure=true, () => {
      let prod_scope = @Async.AsyncScope::new()
      let prod_exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
      let _ = @async.handle_cancellation(() => {
        @async.with_task_group(up_group => {
          let inner = @async.handle_cancellation(() => {
            let up = self.to_pull(prod_scope, up_group)
            for ;; {
              if stopped.val || @async.is_being_cancelled() {
                prod_exit.val = Interrupted(
                  UserRequested("Stream::buffer producer cancelled"),
                )
                break
              }
              match up.next() {
                Emit(chunk) =>
                  for x in chunk {
                    if stopped.val || @async.is_being_cancelled() {
                      prod_exit.val = Interrupted(
                        UserRequested("Stream::buffer producer cancelled"),
                      )
                      return
                    }
                    if !enq.offer(x) {
                      // A `Dropping` buffer rejects elements while staying open:
                      // drop the element and keep producing.
                      if enq.is_open() && !@async.is_being_cancelled() {
                        continue
                      }
                      prod_exit.val = Interrupted(
                        UserRequested("Stream::buffer queue shutdown"),
                      )
                      return
                    }
                  }
                End => {
                  ignore(enq.end())
                  break
                }
                Halt(cause) => {
                  prod_exit.val = cause_to_exit_status(cause)
                  ignore(enq.fail_cause(cause))
                  break
                }
              }
            }
          }) catch {
            err => {
              let defect : @Concurrent.Defect = {
                message: "Stream::buffer producer raised: \{@debug.to_string(err)}",
                location: "Stream::buffer",
              }
              prod_exit.val = Defected(defect)
              ignore(enq.fail_cause(@Concurrent.Cause::die(defect)))
              Some(())
            }
          }
          if inner is None {
            prod_exit.val = Interrupted(
              UserRequested("Stream::buffer producer cancelled"),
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
      scope.add_finalizer_or_run("Stream::buffer", _exit => {
        stopped.val = true
        ignore(q.shutdown())
        task.cancel()
        @async.protect_from_cancel(() => ignore(task.wait())) catch {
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
      if @async.is_being_cancelled() {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("Stream::buffer consumer cancelled"),
          ),
        )
      }
      match deq.take() {
        Value(v) => Emit([v])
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
/// Re-emit all elements of `self` in contiguous chunks of size `chunk_size`
/// (clamped to `>= 1`), flushing any final non-empty partial chunk on `End`.
pub fn[A, E] Stream::rechunk(
  self : Stream[A, E],
  chunk_size : Int32,
) -> Stream[A, E] {
  let size = clamp_positive(chunk_size)
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let pending : @deque.Deque[A] = @deque.Deque([])
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        if pending.length() >= size {
          let out : Array[A] = Array(capacity=size)
          for _ in 0..<size {
            if pending.pop_front() is Some(x) {
              out.push(x)
            }
          }
          return Emit(out)
        }
        match up.next() {
          Emit(chunk) =>
            for x in chunk {
              pending.push_back(x)
            }
          End => {
            done.val = true
            if pending.is_empty() {
              return End
            }
            let out : Array[A] = Array(capacity=pending.length())
            while pending.pop_front() is Some(x) {
              out.push(x)
            }
            return Emit(out)
          }
          Halt(cause) => {
            done.val = true
            pending.clear()
            return Halt(cause)
          }
        }
      }
    })
  })
}

///|
/// Reify each non-empty internal chunk emitted by `self` as a single `Array[A]` element.
pub fn[A, E] Stream::chunks(self : Stream[A, E]) -> Stream[Array[A], E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) => if !chunk.is_empty() { return Emit([chunk]) }
          End => return End
          Halt(cause) => return Halt(cause)
        }
      }
    })
  })
}

///|
/// Flatten a `Stream[Array[A], E]` into a `Stream[A, E]` by emitting each non-empty
/// inner array as a chunk.
#alias(flatten_array)
pub fn[A, E] Stream::flatten_chunks(self : Stream[Array[A], E]) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let buf : Ref[Array[Array[A]]] = { val: [], }
    let idx : Ref[Int32] = { val: 0, }
    Pull::new(() => {
      for ;; {
        if idx.val < buf.val.length() {
          let chunk = buf.val[idx.val]
          idx.val = idx.val + 1
          if !chunk.is_empty() {
            return Emit(chunk)
          }
          continue
        }
        match up.next() {
          Emit(chunks_arr) => {
            buf.val = chunks_arr
            idx.val = 0
          }
          End => return End
          Halt(cause) => return Halt(cause)
        }
      }
    })
  })
}

///|
/// Flatten a `Stream[Iter[A], E]` lazily into a `Stream[A, E]`, pulling from each
/// inner iterator without eagerly materializing all iterators at once.
#alias(flatten_iterable)
pub fn[A, E] Stream::flatten_iter(self : Stream[Iter[A], E]) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let buf : Ref[Array[Iter[A]]] = { val: [], }
    let idx : Ref[Int32] = { val: 0, }
    let cur_iter : Ref[Iter[A]?] = { val: None, }
    Pull::new(() => {
      for ;; {
        match cur_iter.val {
          Some(it) => {
            let chunk : Array[A] = []
            for _ in 0..<64 {
              match it.next() {
                Some(v) => chunk.push(v)
                None => {
                  cur_iter.val = None
                  break
                }
              }
            }
            if !chunk.is_empty() {
              return Emit(chunk)
            }
          }
          None =>
            if idx.val < buf.val.length() {
              cur_iter.val = Some(buf.val[idx.val])
              idx.val = idx.val + 1
            } else {
              match up.next() {
                Emit(iters) => {
                  buf.val = iters
                  idx.val = 0
                }
                End => return End
                Halt(cause) => return Halt(cause)
              }
            }
        }
      }
    })
  })
}

///|
/// Emit only the last `n` elements of `self` once upstream ends. When upstream
/// fails, the last `n` elements seen so far are emitted before the failure (as
/// Effect's `Stream.takeRight` does). If `n <= 0`, returns an empty stream.
pub fn[A, E] Stream::take_right(self : Stream[A, E], n : Int32) -> Stream[A, E] {
  if n <= 0 {
    return Stream::empty()
  }
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let done : Ref[Bool] = { val: false, }
    let pending_halt : Ref[@Concurrent.Cause[E]?] = { val: None, }
    // Lives across pulls so a cancelled pull does not lose the window.
    let ring : @deque.Deque[A] = @deque.Deque([])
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
          Emit(chunk) =>
            for x in chunk {
              if ring.length() >= n {
                ignore(ring.pop_front())
              }
              ring.push_back(x)
            }
          End => {
            done.val = true
            if ring.is_empty() {
              return End
            }
            let out : Array[A] = Array(capacity=ring.length())
            while ring.pop_front() is Some(x) {
              out.push(x)
            }
            return Emit(out)
          }
          Halt(cause) => {
            if is_cancelled_pull(cause) {
              return Halt(cause)
            }
            done.val = true
            if ring.is_empty() {
              return Halt(cause)
            }
            let out : Array[A] = Array(capacity=ring.length())
            while ring.pop_front() is Some(x) {
              out.push(x)
            }
            pending_halt.val = Some(cause)
            return Emit(out)
          }
        }
      }
    })
  })
}

///|
/// Drop the last `n` elements of `self`, emitting all preceding elements in order.
/// If `n <= 0`, returns `self` unchanged.
pub fn[A, E] Stream::drop_right(self : Stream[A, E], n : Int32) -> Stream[A, E] {
  if n <= 0 {
    return self
  }
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let window : @deque.Deque[A] = @deque.Deque([])
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let out : Array[A] = []
            for x in chunk {
              window.push_back(x)
              if window.length() > n {
                if window.pop_front() is Some(v) {
                  out.push(v)
                }
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          End => {
            done.val = true
            window.clear()
            return End
          }
          Halt(cause) => {
            done.val = true
            window.clear()
            return Halt(cause)
          }
        }
      }
    })
  })
}

///|
/// Emit elements until `predicate(x)` returns `true` (inclusive of the matching
/// element), then immediately close the forked upstream `AsyncScope`.
pub fn[A, E] Stream::take_until(
  self : Stream[A, E],
  predicate : (A) -> Bool,
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let child_scope = match scope.fork() {
      Ok(c) => c
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let up = self.to_pull(child_scope, group)
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let out : Array[A] = []
            let mut matched = false
            for x in chunk {
              out.push(x)
              if predicate(x) {
                matched = true
                break
              }
            }
            if matched {
              done.val = true
              ignore(child_scope.close_sequential(Succeeded, 5000))
            }
            if !out.is_empty() {
              return Emit(out)
            }
            if matched {
              return End
            }
          }
          End => {
            done.val = true
            ignore(child_scope.close_sequential(Succeeded, 5000))
            return End
          }
          Halt(cause) => {
            done.val = true
            ignore(
              child_scope.close_sequential(cause_to_exit_status(cause), 5000),
            )
            return Halt(cause)
          }
        }
      }
    })
  })
}

///|
/// Drop elements until `predicate(x)` returns `true` (dropping the matching element
/// as well), then emit all subsequent elements unchanged.
pub fn[A, E] Stream::drop_until(
  self : Stream[A, E],
  predicate : (A) -> Bool,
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
              let out : Array[A] = []
              for x in chunk {
                if dropping.val {
                  if predicate(x) {
                    dropping.val = false
                  }
                } else {
                  out.push(x)
                }
              }
              if !out.is_empty() {
                return Emit(out)
              }
            }
          End => return End
          Halt(cause) => return Halt(cause)
        }
      }
    })
  })
}

///|
/// Insert `middle` between every pair of consecutive elements emitted by `self`.
pub fn[A, E] Stream::intersperse(
  self : Stream[A, E],
  middle : A,
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let has_prev : Ref[Bool] = { val: false, }
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[A] = Array(capacity=chunk.length() * 2)
              for x in chunk {
                if has_prev.val {
                  out.push(middle)
                }
                has_prev.val = true
                out.push(x)
              }
              return Emit(out)
            }
          End => return End
          Halt(cause) => return Halt(cause)
        }
      }
    })
  })
}

///|
/// Pointwise zip `self` and `other`, combining each pair with `f(a, b)`.
pub fn[A, B, C, E] Stream::zip_with(
  self : Stream[A, E],
  other : Stream[B, E],
  f : (A, B) -> C,
) -> Stream[C, E] {
  self.zip(other).map(pair => f(pair.0, pair.1))
}

///|
/// Concurrently combine `self` and `other`, emitting `(latest_a, latest_b)` whenever
/// either stream emits a new element after both streams have emitted at least once.
/// Both producers are bound to the stream's `AsyncScope` and cancelled deterministically.
pub fn[A, B, E] Stream::zip_latest(
  self : Stream[A, E],
  other : Stream[B, E],
) -> Stream[(A, B), E] {
  Stream::from_pull((scope, group) => {
    let q : @aqueue.Queue[ZipLatestMsg[A, B, E]] = @aqueue.Queue(
      kind=Blocking(32),
    )
    let stopped : Ref[Bool] = { val: false, }
    let t_left = group.spawn(no_wait=true, allow_failure=true, () => {
      let prod_scope = @Async.AsyncScope::new()
      let prod_exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
      let _ = @async.handle_cancellation(() => {
        @async.with_task_group(up_group => {
          let inner = @async.handle_cancellation(() => {
            let up = self.to_pull(prod_scope, up_group)
            for ;; {
              if stopped.val || @async.is_being_cancelled() {
                prod_exit.val = Interrupted(
                  UserRequested("Stream::zip_latest left cancelled"),
                )
                break
              }
              match up.next() {
                Emit(chunk) =>
                  for x in chunk {
                    let ok = @async.handle_cancellation(() => {
                      q.put(LeftVal(x))
                      true
                    }) catch {
                      _ => Some(false)
                    }
                    match ok {
                      Some(true) => ()
                      _ => return
                    }
                  }
                End => {
                  let _ = @async.handle_cancellation(() => q.put(LeftEnd)) catch {
                    _ => None
                  }
                  break
                }
                Halt(cause) => {
                  prod_exit.val = cause_to_exit_status(cause)
                  let _ = @async.handle_cancellation(() => {
                    q.put(SideHalt(cause))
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
                message: "Stream::zip_latest left raised: \{@debug.to_string(err)}",
                location: "Stream::zip_latest",
              }
              prod_exit.val = Defected(defect)
              let _ = @async.handle_cancellation(() => {
                q.put(SideHalt(@Concurrent.Cause::die(defect)))
              }) catch {
                _ => None
              }
              Some(())
            }
          }
          if inner is None {
            prod_exit.val = Interrupted(
              UserRequested("Stream::zip_latest left cancelled"),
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
    let t_right = group.spawn(no_wait=true, allow_failure=true, () => {
      let prod_scope = @Async.AsyncScope::new()
      let prod_exit : Ref[@Concurrent.ExitStatus] = { val: Succeeded, }
      let _ = @async.handle_cancellation(() => {
        @async.with_task_group(up_group => {
          let inner = @async.handle_cancellation(() => {
            let up = other.to_pull(prod_scope, up_group)
            for ;; {
              if stopped.val || @async.is_being_cancelled() {
                prod_exit.val = Interrupted(
                  UserRequested("Stream::zip_latest right cancelled"),
                )
                break
              }
              match up.next() {
                Emit(chunk) =>
                  for y in chunk {
                    let ok = @async.handle_cancellation(() => {
                      q.put(RightVal(y))
                      true
                    }) catch {
                      _ => Some(false)
                    }
                    match ok {
                      Some(true) => ()
                      _ => return
                    }
                  }
                End => {
                  let _ = @async.handle_cancellation(() => q.put(RightEnd)) catch {
                    _ => None
                  }
                  break
                }
                Halt(cause) => {
                  prod_exit.val = cause_to_exit_status(cause)
                  let _ = @async.handle_cancellation(() => {
                    q.put(SideHalt(cause))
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
                message: "Stream::zip_latest right raised: \{@debug.to_string(err)}",
                location: "Stream::zip_latest",
              }
              prod_exit.val = Defected(defect)
              let _ = @async.handle_cancellation(() => {
                q.put(SideHalt(@Concurrent.Cause::die(defect)))
              }) catch {
                _ => None
              }
              Some(())
            }
          }
          if inner is None {
            prod_exit.val = Interrupted(
              UserRequested("Stream::zip_latest right cancelled"),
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
    let stop_both : async () -> Unit noraise = () => {
      stopped.val = true
      q.close(clear=true)
      t_left.cancel()
      t_right.cancel()
      @async.protect_from_cancel(() => {
        ignore(t_left.wait())
        ignore(t_right.wait())
      }) catch {
        _ => ()
      }
    }
    ignore(
      scope.add_finalizer_or_run("Stream::zip_latest", _exit => {
        stop_both()
        Ok(())
      }),
    )
    let latest_a : Ref[A?] = { val: None, }
    let latest_b : Ref[B?] = { val: None, }
    let left_done : Ref[Bool] = { val: false, }
    let right_done : Ref[Bool] = { val: false, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        if (left_done.val && right_done.val) ||
          (left_done.val && latest_a.val is None) ||
          (right_done.val && latest_b.val is None) {
          done.val = true
          stop_both()
          return End
        }
        let mut msg_opt : ZipLatestMsg[A, B, E]? = None
        let mut closed = false
        let st = @async.handle_cancellation(() => msg_opt = Some(q.get())) catch {
          _ => {
            closed = true
            Some(())
          }
        }
        if st is None {
          done.val = true
          return Halt(
            @Concurrent.Cause::interrupt(
              UserRequested("Stream::zip_latest consumer cancelled"),
            ),
          )
        }
        if closed {
          done.val = true
          return End
        }
        match msg_opt {
          Some(LeftVal(a)) => {
            latest_a.val = Some(a)
            match latest_b.val {
              Some(b) => return Emit([(a, b)])
              None => ()
            }
          }
          Some(RightVal(b)) => {
            latest_b.val = Some(b)
            match latest_a.val {
              Some(a) => return Emit([(a, b)])
              None => ()
            }
          }
          Some(LeftEnd) => left_done.val = true
          Some(RightEnd) => right_done.val = true
          Some(SideHalt(cause)) => {
            done.val = true
            stop_both()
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
/// Pair each element of `self` with its 0-based `Int32` index `(element, index)`.
pub fn[A, E] Stream::zip_with_index(
  self : Stream[A, E],
) -> Stream[(A, Int32), E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let idx : Ref[Int32] = { val: 0, }
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[(A, Int32)] = Array(capacity=chunk.length())
              for x in chunk {
                out.push((x, idx.val))
                idx.val = idx.val + 1
              }
              return Emit(out)
            }
          End => return End
          Halt(cause) => return Halt(cause)
        }
      }
    })
  })
}

///|
/// Pair each element with the previous element (`None` for the first element).
pub fn[A, E] Stream::zip_with_previous(
  self : Stream[A, E],
) -> Stream[(A?, A), E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let prev : Ref[A?] = { val: None, }
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[(A?, A)] = Array(capacity=chunk.length())
              for x in chunk {
                out.push((prev.val, x))
                prev.val = Some(x)
              }
              return Emit(out)
            }
          End => return End
          Halt(cause) => return Halt(cause)
        }
      }
    })
  })
}

///|
/// Pair each element with the next element (`None` for the final element).
pub fn[A, E] Stream::zip_with_next(self : Stream[A, E]) -> Stream[(A, A?), E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let pending : Ref[A?] = { val: None, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[(A, A?)] = []
              for x in chunk {
                match pending.val {
                  Some(p) => out.push((p, Some(x)))
                  None => ()
                }
                pending.val = Some(x)
              }
              if !out.is_empty() {
                return Emit(out)
              }
            }
          End => {
            done.val = true
            match pending.val {
              Some(last) => {
                pending.val = None
                return Emit([(last, None)])
              }
              None => return End
            }
          }
          Halt(cause) => {
            done.val = true
            pending.val = None
            return Halt(cause)
          }
        }
      }
    })
  })
}

///|
/// Pair each element with both its predecessor and successor `(prev?, current, next?)`.
pub fn[A, E] Stream::zip_with_previous_and_next(
  self : Stream[A, E],
) -> Stream[(A?, A, A?), E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let prev : Ref[A?] = { val: None, }
    let cur : Ref[A?] = { val: None, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[(A?, A, A?)] = []
              for x in chunk {
                match cur.val {
                  Some(c) => {
                    out.push((prev.val, c, Some(x)))
                    prev.val = Some(c)
                  }
                  None => ()
                }
                cur.val = Some(x)
              }
              if !out.is_empty() {
                return Emit(out)
              }
            }
          End => {
            done.val = true
            match cur.val {
              Some(c) => {
                cur.val = None
                return Emit([(prev.val, c, None)])
              }
              None => return End
            }
          }
          Halt(cause) => {
            done.val = true
            cur.val = None
            return Halt(cause)
          }
        }
      }
    })
  })
}

///|
/// Stateful async running fold emitting `initial` first, followed by each
/// accumulated state returned by `f(state, a)`.
pub fn[A, S, E] Stream::scan_async(
  self : Stream[A, E],
  initial : S,
  f : async (S, A) -> @Concurrent.Outcome[S, E],
) -> Stream[S, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let state : Ref[S] = { val: initial, }
    let emitted_init : Ref[Bool] = { val: false, }
    let done : Ref[Bool] = { val: false, }
    // a failure partway through a chunk emits the successful prefix first
    let pending_halt : Ref[@Concurrent.Cause[E]?] = { val: None, }
    Pull::new(() => {
      if pending_halt.val is Some(cause) {
        pending_halt.val = None
        return Halt(cause)
      }
      if done.val {
        return End
      }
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
                if @async.is_being_cancelled() {
                  done.val = true
                  return Halt(
                    @Concurrent.Cause::interrupt(
                      UserRequested("Stream::scan_async cancelled"),
                    ),
                  )
                }
                let res : @Concurrent.Outcome[S, E] = match
                  (@async.handle_cancellation(() => f(state.val, x)) catch {
                    err =>
                      Some(
                        @Concurrent.Outcome::Defect({
                          message: "Stream::scan_async raised: \{@debug.to_string(err)}",
                          location: "Stream::scan_async",
                        }),
                      )
                  }) {
                  Some(o) => o
                  None =>
                    @Concurrent.Outcome::Interrupted(
                      UserRequested("Stream::scan_async cancelled"),
                    )
                }
                match res {
                  Success(next) => {
                    state.val = next
                    out.push(next)
                  }
                  other => {
                    done.val = true
                    if out.is_empty() {
                      return Halt(other.to_cause())
                    }
                    pending_halt.val = Some(other.to_cause())
                    return Emit(out)
                  }
                }
              }
              return Emit(out)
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
    })
  })
}

///|
/// Stateful pure mapping threading accumulator `S` across elements and emitting
/// the `B` outputs while preserving chunk boundaries.
pub fn[A, S, B, E] Stream::map_accum(
  self : Stream[A, E],
  initial : S,
  f : (S, A) -> (S, B),
) -> Stream[B, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let state : Ref[S] = { val: initial, }
    Pull::new(() => {
      for ;; {
        match up.next() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[B] = Array(capacity=chunk.length())
              for x in chunk {
                let (next_s, b) = f(state.val, x)
                state.val = next_s
                out.push(b)
              }
              return Emit(out)
            }
          End => return End
          Halt(cause) => return Halt(cause)
        }
      }
    })
  })
}

///|
/// Stateful async mapping threading accumulator `S` across elements and emitting
/// the `B` outputs, halting immediately on the first non-success `Outcome`.
pub fn[A, S, B, E] Stream::map_accum_async(
  self : Stream[A, E],
  initial : S,
  f : async (S, A) -> @Concurrent.Outcome[(S, B), E],
) -> Stream[B, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let state : Ref[S] = { val: initial, }
    let done : Ref[Bool] = { val: false, }
    // a failure partway through a chunk emits the successful prefix first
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
          Emit(chunk) =>
            if !chunk.is_empty() {
              let out : Array[B] = Array(capacity=chunk.length())
              for x in chunk {
                if @async.is_being_cancelled() {
                  done.val = true
                  return Halt(
                    @Concurrent.Cause::interrupt(
                      UserRequested("Stream::map_accum_async cancelled"),
                    ),
                  )
                }
                let res : @Concurrent.Outcome[(S, B), E] = match
                  (@async.handle_cancellation(() => f(state.val, x)) catch {
                    err =>
                      Some(
                        @Concurrent.Outcome::Defect({
                          message: "Stream::map_accum_async raised: \{@debug.to_string(err)}",
                          location: "Stream::map_accum_async",
                        }),
                      )
                  }) {
                  Some(o) => o
                  None =>
                    @Concurrent.Outcome::Interrupted(
                      UserRequested("Stream::map_accum_async cancelled"),
                    )
                }
                match res {
                  Success((next_s, b)) => {
                    state.val = next_s
                    out.push(b)
                  }
                  other => {
                    done.val = true
                    if out.is_empty() {
                      return Halt(other.to_cause())
                    }
                    pending_halt.val = Some(other.to_cause())
                    return Emit(out)
                  }
                }
              }
              return Emit(out)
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
    })
  })
}

///|
/// Filter elements asynchronously using `predicate`, retaining elements for which
/// `predicate(a)` returns `Success(true)` and halting on non-success outcomes.
pub fn[A, E] Stream::filter_async(
  self : Stream[A, E],
  predicate : async (A) -> @Concurrent.Outcome[Bool, E],
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match up.next() {
          Emit(chunk) => {
            let out : Array[A] = []
            for x in chunk {
              if @async.is_being_cancelled() {
                done.val = true
                return Halt(
                  @Concurrent.Cause::interrupt(
                    UserRequested("Stream::filter_async cancelled"),
                  ),
                )
              }
              let res : @Concurrent.Outcome[Bool, E] = match
                (@async.handle_cancellation(() => predicate(x)) catch {
                  err =>
                    Some(
                      @Concurrent.Outcome::Defect({
                        message: "Stream::filter_async raised: \{@debug.to_string(err)}",
                        location: "Stream::filter_async",
                      }),
                    )
                }) {
                Some(o) => o
                None =>
                  @Concurrent.Outcome::Interrupted(
                    UserRequested("Stream::filter_async cancelled"),
                  )
              }
              match res {
                Success(true) => out.push(x)
                Success(false) => ()
                other => {
                  done.val = true
                  return Halt(other.to_cause())
                }
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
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
    })
  })
}

///|
/// End the stream cleanly (`End`) if no chunk arrives from upstream within `duration`.
/// Accepts any `@Concurrent.ToDuration` and an optional `@Async.AsyncClock`.
pub fn[A, E, D : @Concurrent.ToDuration] Stream::timeout(
  self : Stream[A, E],
  duration : D,
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> Stream[A, E] {
  let dur = duration.to_duration()
  Stream::from_pull((scope, group) => {
    let primary_scope = match scope.fork() {
      Ok(s) => s
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let up_q = spawn_upstream_pump(
      self, primary_scope, group, 16, "Stream::timeout",
    )
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      let step_out : @Concurrent.Outcome[PullStep[A, E]?, Unit] = clock.timeout_outcome(
        dur,
        () => pull_queue_outcome(up_q, "Stream::timeout cancelled"),
      )
      match step_out {
        Success(Some(Emit(c))) => Emit(c)
        Success(Some(End)) | Success(None) => {
          done.val = true
          ignore(primary_scope.close_sequential(Succeeded, 5000))
          End
        }
        Success(Some(Halt(cause))) => {
          done.val = true
          ignore(
            primary_scope.close_sequential(cause_to_exit_status(cause), 5000),
          )
          Halt(cause)
        }
        Interrupted(TimedOut(_)) | InterruptedWithCleanup(TimedOut(_), _) => {
          done.val = true
          ignore(primary_scope.close_sequential(Succeeded, 5000))
          End
        }
        Interrupted(reason) | InterruptedWithCleanup(reason, _) => {
          done.val = true
          ignore(primary_scope.close_sequential(Interrupted(reason), 5000))
          Halt(@Concurrent.Cause::interrupt(reason))
        }
        Defect(d) => {
          done.val = true
          ignore(primary_scope.close_sequential(Defected(d), 5000))
          Halt(@Concurrent.Cause::die(d))
        }
        Failure(_) | FailureWithCleanup(_, _) => {
          done.val = true
          ignore(primary_scope.close_sequential(Succeeded, 5000))
          End
        }
      }
    })
  })
}

///|
/// Halt the stream with typed failure `on_timeout()` if no chunk arrives from
/// upstream within `duration`.
pub fn[A, E, D : @Concurrent.ToDuration] Stream::timeout_fail(
  self : Stream[A, E],
  duration : D,
  on_timeout : () -> E,
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> Stream[A, E] {
  let dur = duration.to_duration()
  Stream::from_pull((scope, group) => {
    let primary_scope = match scope.fork() {
      Ok(s) => s
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let up_q = spawn_upstream_pump(
      self, primary_scope, group, 16, "Stream::timeout_fail",
    )
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      let step_out : @Concurrent.Outcome[PullStep[A, E]?, Unit] = clock.timeout_outcome(
        dur,
        () => pull_queue_outcome(up_q, "Stream::timeout_fail cancelled"),
      )
      match step_out {
        Success(Some(Emit(c))) => Emit(c)
        Success(Some(End)) | Success(None) => {
          done.val = true
          ignore(primary_scope.close_sequential(Succeeded, 5000))
          End
        }
        Success(Some(Halt(cause))) => {
          done.val = true
          ignore(
            primary_scope.close_sequential(cause_to_exit_status(cause), 5000),
          )
          Halt(cause)
        }
        Interrupted(TimedOut(_)) | InterruptedWithCleanup(TimedOut(_), _) => {
          done.val = true
          let cause = @Concurrent.Cause::fail(on_timeout())
          ignore(
            primary_scope.close_sequential(cause_to_exit_status(cause), 5000),
          )
          Halt(cause)
        }
        Interrupted(reason) | InterruptedWithCleanup(reason, _) => {
          done.val = true
          ignore(primary_scope.close_sequential(Interrupted(reason), 5000))
          Halt(@Concurrent.Cause::interrupt(reason))
        }
        Defect(d) => {
          done.val = true
          ignore(primary_scope.close_sequential(Defected(d), 5000))
          Halt(@Concurrent.Cause::die(d))
        }
        Failure(_) | FailureWithCleanup(_, _) => {
          done.val = true
          ignore(primary_scope.close_sequential(Succeeded, 5000))
          End
        }
      }
    })
  })
}

///|
/// Switch to `fallback` if no chunk arrives from `self` within `duration`,
/// immediately cancelling and finalizing the timed-out primary upstream.
#alias(timeout_or_else)
pub fn[A, E, D : @Concurrent.ToDuration] Stream::timeout_to(
  self : Stream[A, E],
  duration : D,
  fallback : Stream[A, E],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> Stream[A, E] {
  let dur = duration.to_duration()
  Stream::from_pull((scope, group) => {
    let primary_scope = match scope.fork() {
      Ok(s) => s
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let up_q = spawn_upstream_pump(
      self, primary_scope, group, 16, "Stream::timeout_to",
    )
    let fb_pull : Ref[Pull[A, E]?] = { val: None, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        match fb_pull.val {
          Some(fp) =>
            match fp.next() {
              Emit(c) => if !c.is_empty() { return Emit(c) }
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
          None => {
            let step_out : @Concurrent.Outcome[PullStep[A, E]?, Unit] = clock.timeout_outcome(
              dur,
              () => pull_queue_outcome(up_q, "Stream::timeout_to cancelled"),
            )
            match step_out {
              Success(Some(Emit(c))) => return Emit(c)
              Success(Some(End)) | Success(None) => {
                done.val = true
                ignore(primary_scope.close_sequential(Succeeded, 5000))
                return End
              }
              Success(Some(Halt(cause))) => {
                done.val = true
                ignore(
                  primary_scope.close_sequential(
                    cause_to_exit_status(cause),
                    5000,
                  ),
                )
                return Halt(cause)
              }
              Interrupted(TimedOut(_))
              | InterruptedWithCleanup(TimedOut(_), _) => {
                ignore(primary_scope.close_sequential(Succeeded, 5000))
                match scope.fork() {
                  Ok(fb_scope) =>
                    fb_pull.val = Some(fallback.to_pull(fb_scope, group))
                  Err(msg) => {
                    done.val = true
                    return Halt(
                      @Concurrent.Cause::interrupt(UserRequested(msg)),
                    )
                  }
                }
              }
              Interrupted(reason) | InterruptedWithCleanup(reason, _) => {
                done.val = true
                ignore(
                  primary_scope.close_sequential(Interrupted(reason), 5000),
                )
                return Halt(@Concurrent.Cause::interrupt(reason))
              }
              Defect(d) => {
                done.val = true
                ignore(primary_scope.close_sequential(Defected(d), 5000))
                return Halt(@Concurrent.Cause::die(d))
              }
              Failure(_) | FailureWithCleanup(_, _) => {
                done.val = true
                ignore(primary_scope.close_sequential(Succeeded, 5000))
                return End
              }
            }
          }
        }
      }
    })
  })
}

///|
/// Preemptively interrupt and end this stream cleanly (`End`) as soon as `signal`
/// completes, even while awaiting a slow in-flight upstream pull.
pub fn[A, E, DVal, DErr] Stream::interrupt_when(
  self : Stream[A, E],
  signal : @Async.Deferred[DVal, DErr],
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    if signal.is_done() {
      return Pull::empty()
    }
    let child_scope = match scope.fork() {
      Ok(s) => s
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let up_q = spawn_upstream_pump(
      self, child_scope, group, 16, "Stream::interrupt_when",
    )
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      if signal.is_done() {
        done.val = true
        ignore(child_scope.close_sequential(Succeeded, 5000))
        return End
      }
      let racers : Array[
        (String, async () -> @Concurrent.Outcome[PullStep[A, E]?, Unit]),
      ] = [
        (
          "signal",
          () => {
            match signal.wait() {
              ExitFailure(_) if !signal.is_done() =>
                @Concurrent.Outcome::Interrupted(
                  UserRequested("Stream::interrupt_when cancelled"),
                )
              _ => @Concurrent.Outcome::Success(None)
            }
          },
        ),
        (
          "upstream",
          () => {
            match pull_queue_outcome(up_q, "Stream::interrupt_when cancelled") {
              Success(Some(s)) => @Concurrent.Outcome::Success(Some(s))
              Success(None) => @Concurrent.Outcome::Success(Some(End))
              Interrupted(reason) | InterruptedWithCleanup(reason, _) =>
                @Concurrent.Outcome::Interrupted(reason)
              Failure(u) | FailureWithCleanup(u, _) =>
                @Concurrent.Outcome::Failure(u)
              Defect(d) => @Concurrent.Outcome::Defect(d)
            }
          },
        ),
      ]
      let (_, raced) : (String, @Concurrent.Outcome[PullStep[A, E]?, Unit]) = @Async.race_outcomes(
        racers[:],
      )
      match raced {
        Success(None) => {
          done.val = true
          ignore(child_scope.close_sequential(Succeeded, 5000))
          End
        }
        Success(Some(Emit(c))) => Emit(c)
        Success(Some(End)) => {
          done.val = true
          ignore(child_scope.close_sequential(Succeeded, 5000))
          End
        }
        Success(Some(Halt(cause))) => {
          done.val = true
          ignore(
            child_scope.close_sequential(cause_to_exit_status(cause), 5000),
          )
          Halt(cause)
        }
        Interrupted(reason) | InterruptedWithCleanup(reason, _) => {
          done.val = true
          ignore(child_scope.close_sequential(Interrupted(reason), 5000))
          Halt(@Concurrent.Cause::interrupt(reason))
        }
        Defect(d) => {
          done.val = true
          ignore(child_scope.close_sequential(Defected(d), 5000))
          Halt(@Concurrent.Cause::die(d))
        }
        Failure(_) | FailureWithCleanup(_, _) => {
          done.val = true
          ignore(child_scope.close_sequential(Succeeded, 5000))
          End
        }
      }
    })
  })
}

///|
/// Cooperatively halt this stream cleanly (`End`) on the next pull boundary once
/// `signal` completes, without preempting an already in-flight pull.
pub fn[A, E, DVal, DErr] Stream::halt_when(
  self : Stream[A, E],
  signal : @Async.Deferred[DVal, DErr],
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    if signal.is_done() {
      return Pull::empty()
    }
    let child_scope = match scope.fork() {
      Ok(s) => s
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let up = self.to_pull(child_scope, group)
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      if signal.is_done() {
        done.val = true
        ignore(child_scope.close_sequential(Succeeded, 5000))
        return End
      }
      match up.next() {
        Emit(c) => Emit(c)
        End => {
          done.val = true
          ignore(child_scope.close_sequential(Succeeded, 5000))
          End
        }
        Halt(cause) => {
          done.val = true
          ignore(
            child_scope.close_sequential(cause_to_exit_status(cause), 5000),
          )
          Halt(cause)
        }
      }
    })
  })
}

///|
/// Retry this stream from the beginning on typed domain failures (`E`) according
/// to `schedule` and `clock`. Defects and pure interruptions never retry; a typed
/// failure next to an interruption does (Effect's `findRecoverableError`).
pub fn[A, E, Out] Stream::retry(
  self : Stream[A, E],
  schedule : @Schedule.StepSchedule[Out, E],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    // Effect resets the schedule as soon as an element passes through again
    let driver : Ref[@Schedule.StepDriver[Out, E]] = {
      val: schedule.to_driver(),
    }
    let retried : Ref[Bool] = { val: false, }
    let cur_scope : Ref[@Async.AsyncScope?] = { val: None, }
    let cur_pull : Ref[Pull[A, E]?] = { val: None, }
    let done : Ref[Bool] = { val: false, }
    match scope.fork() {
      Ok(s) => {
        cur_scope.val = Some(s)
        cur_pull.val = Some(self.to_pull(s, group))
      }
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        let pull = match cur_pull.val {
          Some(p) => p
          None => {
            done.val = true
            return End
          }
        }
        match pull.next() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              if retried.val {
                retried.val = false
                driver.val = schedule.to_driver()
              }
              return Emit(chunk)
            }
          End => {
            done.val = true
            match cur_scope.val {
              Some(sc) => {
                cur_scope.val = None
                ignore(sc.close_sequential(Succeeded, 5000))
              }
              None => ()
            }
            return End
          }
          Halt(cause) => {
            match cur_scope.val {
              Some(sc) => {
                cur_scope.val = None
                ignore(sc.close_sequential(cause_to_exit_status(cause), 5000))
              }
              None => ()
            }
            // Effect's findRecoverableError: a defect is never retried; a
            // typed failure is retried even next to an interruption, unless
            // this fiber itself is being cancelled
            if cause.has_dies() || @async.is_being_cancelled() {
              done.val = true
              return Halt(cause)
            }
            match cause.first_failure() {
              Some(err) =>
                match driver.val.step(clock.now_ms(), err) {
                  Continue(_, delay_ms) => {
                    retried.val = true
                    if delay_ms > 0L {
                      if !clock.sleep_ms(delay_ms) ||
                        @async.is_being_cancelled() {
                        done.val = true
                        return Halt(
                          @Concurrent.Cause::interrupt(
                            UserRequested("Stream::retry backoff cancelled"),
                          ),
                        )
                      }
                    }
                    match scope.fork() {
                      Ok(next_sc) => {
                        cur_scope.val = Some(next_sc)
                        cur_pull.val = Some(self.to_pull(next_sc, group))
                      }
                      Err(msg) => {
                        done.val = true
                        return Halt(
                          @Concurrent.Cause::interrupt(UserRequested(msg)),
                        )
                      }
                    }
                  }
                  Done(_) => {
                    done.val = true
                    return Halt(cause)
                  }
                }
              None => {
                done.val = true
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
/// Pace emissions of `self` according to `schedule`, feeding each element `a` into
/// `schedule` and sleeping each returned delay on `clock` until the schedule returns `Done`.
pub fn[A, E, Out] Stream::schedule(
  self : Stream[A, E],
  schedule : @Schedule.StepSchedule[Out, A],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let driver = schedule.to_driver()
    let buf : Ref[Array[A]] = { val: [], }
    let idx : Ref[Int32] = { val: 0, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      for ;; {
        if idx.val < buf.val.length() {
          let x = buf.val[idx.val]
          idx.val = idx.val + 1
          match driver.step(clock.now_ms(), x) {
            Continue(_, delay_ms) => {
              if delay_ms > 0L {
                if !clock.sleep_ms(delay_ms) || @async.is_being_cancelled() {
                  done.val = true
                  return Halt(
                    @Concurrent.Cause::interrupt(
                      UserRequested("Stream::schedule sleep cancelled"),
                    ),
                  )
                }
              }
              return Emit([x])
            }
            Done(_) => {
              done.val = true
              return End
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
          Halt(cause) => {
            if !is_cancelled_pull(cause) {
              done.val = true
            }
            return Halt(cause)
          }
        }
      }
    })
  })
}

///|
/// Observe the first typed domain failure `E` via side-effect `f` without
/// altering or swallowing the failure cause.
pub fn[A, E] Stream::tap_error(
  self : Stream[A, E],
  f : (E) -> Unit,
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    Pull::new(() => {
      match up.next() {
        Emit(c) => Emit(c)
        End => End
        Halt(cause) => {
          if cause.first_failure() is Some(e) {
            f(e)
          }
          Halt(cause)
        }
      }
    })
  })
}

///|
/// Selectively recover from typed domain failures where `recover(e)` returns
/// `Some(fallback)`, propagating unmatched failures, defects, and interruptions unchanged.
#alias(catch_filter)
pub fn[A, E] Stream::catch_some(
  self : Stream[A, E],
  recover : (E) -> Stream[A, E]?,
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let primary_scope = match scope.fork() {
      Ok(c) => c
      Err(msg) =>
        return Pull::halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
    }
    let primary = self.to_pull(primary_scope, group)
    let fallback : Ref[Pull[A, E]?] = { val: None, }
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
                  return Halt(cause)
                }
                match cause.first_failure() {
                  Some(e) =>
                    match recover(e) {
                      Some(fb_stream) =>
                        match scope.fork() {
                          Ok(fb_scope) =>
                            fallback.val = Some(
                              fb_stream.to_pull(fb_scope, group),
                            )
                          Err(msg) => {
                            done.val = true
                            return Halt(
                              @Concurrent.Cause::interrupt(UserRequested(msg)),
                            )
                          }
                        }
                      None => {
                        done.val = true
                        return Halt(cause)
                      }
                    }
                  None => {
                    done.val = true
                    return Halt(cause)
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
/// Recover from any halting `@Concurrent.Cause[E]` (including failures and defects)
/// by switching to `recover(cause)` in a fresh forked scope.
pub fn[A, E, E2] Stream::catch_cause(
  self : Stream[A, E],
  recover : (@Concurrent.Cause[E]) -> Stream[A, E2],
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
                if @async.is_being_cancelled() {
                  done.val = true
                  return Halt(
                    @Concurrent.Cause::interrupt(
                      UserRequested("Stream::catch_cause cancelled"),
                    ),
                  )
                }
                match scope.fork() {
                  Ok(fb_scope) =>
                    fallback.val = Some(recover(cause).to_pull(fb_scope, group))
                  Err(msg) => {
                    done.val = true
                    return Halt(
                      @Concurrent.Cause::interrupt(UserRequested(msg)),
                    )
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
/// Narrow typed domain failures via `refine(e)`: `Some(e2)` becomes typed failure
/// `Fail(e2)` while `None` is escalated into a `Die` defect with `message`.
pub fn[A, E, E2] Stream::refine_or_die(
  self : Stream[A, E],
  refine : (E) -> E2?,
  message~ : String = "Stream::refine_or_die: unrefined error",
) -> Stream[A, E2] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    Pull::new(() => {
      match up.next() {
        Emit(chunk) => Emit(chunk)
        End => End
        Halt(cause) => {
          let reasons : Array[@Concurrent.Reason[E2]] = []
          for r in cause.reasons {
            match r {
              Fail(e) =>
                match refine(e) {
                  Some(e2) => reasons.push(Fail(e2))
                  None =>
                    reasons.push(
                      Die({ message, location: "Stream::refine_or_die", }),
                    )
                }
              Die(d) => reasons.push(Die(d))
              Interrupt(c) => reasons.push(Interrupt(c))
              Cleanup(cf) => reasons.push(Cleanup(cf))
            }
          }
          Halt({ reasons, })
        }
      }
    })
  })
}

///|
/// Repeatedly run `sink` over the elements of `self`, emitting each result
/// (Effect `Stream.transduce`). Each run starts with the previous run's leftover
/// elements. The run that sees upstream end emits its result and the stream
/// ends after it, so an empty stream emits one result and a sink that finishes
/// exactly at the end of input is followed by one result for the empty
/// remainder (`[1, 2, 3, 4]` with `Sink::take(2)` gives `[[1, 2], [3, 4], []]`).
/// A typed upstream failure ends the current run like the end of input: its
/// partial result is emitted, then the stream fails. Defects and interruptions
/// propagate at once. Unlike Effect, a run that consumes no input while
/// upstream is still open ends the stream instead of emitting forever.
pub fn[A, B, E] Stream::transduce(
  self : Stream[A, E],
  sink : Sink[B, A, E],
) -> Stream[B, E] {
  Stream::from_pull((scope, group) => {
    let up = self.to_pull(scope, group)
    let pending : @deque.Deque[A] = @deque.Deque([])
    // Set once upstream has ended (None) or failed (Some(cause)).
    let finished : Ref[@Concurrent.Cause[E]?] = { val: None, }
    let up_done : Ref[Bool] = { val: false, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return match finished.val {
          Some(cause) => {
            finished.val = None
            Halt(cause)
          }
          None => End
        }
      }
      let pulled_count : Ref[Int32] = { val: 0, }
      let saw_end : Ref[Bool] = { val: false, }
      let step_pull : Pull[A, E] = Pull::new(() => {
        if !pending.is_empty() {
          let chunk : Array[A] = Array(capacity=pending.length())
          while pending.pop_front() is Some(x) {
            chunk.push(x)
          }
          pulled_count.val = pulled_count.val + chunk.length()
          return Emit(chunk)
        }
        if up_done.val {
          saw_end.val = true
          return End
        }
        for ;; {
          match up.next() {
            Emit(chunk) =>
              if !chunk.is_empty() {
                pulled_count.val = pulled_count.val + chunk.length()
                return Emit(chunk)
              }
            End => {
              up_done.val = true
              saw_end.val = true
              return End
            }
            Halt(cause) =>
              if cause.has_fails() &&
                !cause.has_dies() &&
                !cause.has_interrupt() {
                // A typed failure ends this run like the end of input; it is
                // raised after the run's result is emitted.
                up_done.val = true
                finished.val = Some(cause)
                saw_end.val = true
                return End
              } else {
                return Halt(cause)
              }
          }
        }
      })
      let child_scope = match scope.fork() {
        Ok(s) => s
        Err(msg) => {
          done.val = true
          return Halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
        }
      }
      let out = (sink.consume_fn)(step_pull, child_scope)
      ignore(child_scope.close_sequential(out.exit_status(), 5000))
      match out {
        Success((b, leftover)) => {
          let mut i = leftover.length() - 1
          while i >= 0 {
            pending.push_front(leftover[i])
            i = i - 1
          }
          if (saw_end.val && pending.is_empty()) || finished.val is Some(_) {
            // Effect drops leftovers once upstream has failed.
            done.val = true
          } else if pulled_count.val <= leftover.length() {
            // No progress: running the sink again would never end.
            done.val = true
          }
          Emit([b])
        }
        other => {
          let cause = other.to_cause()
          if !is_cancelled_pull(cause) {
            done.val = true
            finished.val = None
          }
          Halt(cause)
        }
      }
    })
  })
}

///|
/// Repeatedly aggregate elements of `self` with `sink`, flushing the sink whenever
/// either `sink` completes or `window` elapses since the first element of the batch.
/// Accepts any `@Concurrent.ToDuration`.
pub fn[A, B, E, D : @Concurrent.ToDuration] Stream::aggregate_within(
  self : Stream[A, E],
  sink : Sink[B, A, E],
  window : D,
  clock? : @Async.AsyncClock,
) -> Stream[B, E] {
  let win_ms = clamp_positive(duration_to_ms_i32(window)).to_int64()
  Stream::from_pull((scope, group) => {
    let up_q = spawn_upstream_pump(
      self, scope, group, 16, "Stream::aggregate_within",
    )
    let pending : @deque.Deque[A] = @deque.Deque([])
    let up_done : Ref[Bool] = { val: false, }
    let pending_halt : Ref[@Concurrent.Cause[E]?] = { val: None, }
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      // Wait for at least one element before starting the window timer.
      while pending.is_empty() {
        match pending_halt.val {
          Some(c) => {
            pending_halt.val = None
            done.val = true
            return Halt(c)
          }
          None => ()
        }
        if up_done.val {
          done.val = true
          return End
        }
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
              UserRequested("Stream::aggregate_within cancelled"),
            ),
          )
        }
        if closed {
          up_done.val = true
          done.val = true
          return End
        }
        match step_opt {
          Some(Emit(chunk)) =>
            for x in chunk {
              pending.push_back(x)
            }
          Some(End) | None => {
            up_done.val = true
            done.val = true
            return End
          }
          Some(Halt(cause)) => {
            up_done.val = true
            done.val = true
            return Halt(cause)
          }
        }
      }
      let now_ms = () => {
        match clock {
          Some(c) => c.now_ms()
          None => @async.now()
        }
      }
      let deadline = now_ms() + win_ms
      let consumed_any : Ref[Bool] = { val: false, }
      let window_ended : Ref[Bool] = { val: false, }
      let win_pull : Pull[A, E] = Pull::new(() => {
        if window_ended.val {
          return End
        }
        for ;; {
          if pending.pop_front() is Some(x) {
            consumed_any.val = true
            return Emit([x])
          }
          if up_done.val {
            window_ended.val = true
            return End
          }
          let rem_i64 = deadline - now_ms()
          if rem_i64 <= 0L {
            window_ended.val = true
            return End
          }
          let rem = rem_i64.to_int()
          let mut timed_out = false
          let mut step_opt : PullStep[A, E]? = None
          let mut closed = false
          let st = match clock {
            None =>
              @async.handle_cancellation(() => {
                match @async.with_timeout_opt(rem, () => up_q.get()) {
                  Some(s) => step_opt = Some(s)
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
                () => {
                  pull_queue_outcome(up_q, "Stream::aggregate_within cancelled")
                },
              )
              match out {
                Success(Some(s)) => {
                  step_opt = Some(s)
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
                  window_ended.val = true
                  return Halt(@Concurrent.Cause::die(d))
                }
              }
            }
          }
          if st is None {
            window_ended.val = true
            return Halt(
              @Concurrent.Cause::interrupt(
                UserRequested("Stream::aggregate_within cancelled"),
              ),
            )
          }
          if timed_out {
            window_ended.val = true
            return End
          }
          if closed {
            up_done.val = true
            window_ended.val = true
            return End
          }
          match step_opt {
            Some(Emit(chunk)) =>
              for x in chunk {
                pending.push_back(x)
              }
            Some(End) | None => {
              up_done.val = true
              window_ended.val = true
              return End
            }
            Some(Halt(cause)) => {
              pending_halt.val = Some(cause)
              up_done.val = true
              window_ended.val = true
              return End
            }
          }
        }
      })
      let child_scope = match scope.fork() {
        Ok(s) => s
        Err(msg) => {
          done.val = true
          return Halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
        }
      }
      let out = sink.run_discard_leftover(win_pull, child_scope)
      ignore(child_scope.close_sequential(out.exit_status(), 5000))
      match out {
        Success(b) => {
          if !consumed_any.val {
            done.val = true
          }
          Emit([b])
        }
        other => {
          done.val = true
          Halt(other.to_cause())
        }
      }
    })
  })
}
