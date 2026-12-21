/// - **Overlay**: raii-async — Effect-v4-style pull-driven bidirectional scoped `Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone]` conduit unifying `Stream` and `Sink`.

///|
/// Single pull outcome of a `Channel`, distinguishing an emitted chunk (`Emit`),
/// clean terminal completion carrying `OutDone` (`Done`), and lossless failure/defect/interruption (`Halt`).
#derive(Eq, @debug.Debug)
pub(all) enum ChannelStep[OutElem, OutErr, OutDone] {
  Emit(Array[OutElem])
  Done(OutDone)
  Halt(@Concurrent.Cause[OutErr])
}

///|
pub impl[OutElem : @debug.Debug, OutErr : @debug.Debug, OutDone : @debug.Debug] Show for ChannelStep[
  OutElem,
  OutErr,
  OutDone,
] with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend ChannelStep with Show::{output}

///|
/// Upstream input source fed into a `Channel`, yielding `ChannelStep[InElem, InErr, InDone]`
/// values on demand.
pub struct ChannelInput[InElem, InErr, InDone] {
  priv pull : async () -> ChannelStep[InElem, InErr, InDone] noraise
}

///|
/// Construct a `ChannelInput` from a `noraise` async pull closure.
pub fn[InElem, InErr, InDone] ChannelInput::new(
  pull : async () -> ChannelStep[InElem, InErr, InDone] noraise,
) -> ChannelInput[InElem, InErr, InDone] {
  { pull, }
}

///|
/// Construct an empty `ChannelInput` that immediately signals `Done(done)`.
pub fn[InElem, InErr, InDone] ChannelInput::empty(
  done : InDone,
) -> ChannelInput[InElem, InErr, InDone] {
  { pull: () => Done(done), }
}

///|
/// Adapt a `Pull[InElem, InErr]` into a `ChannelInput[InElem, InErr, InDone]`,
/// terminating with `Done(done)` when `pull` yields `End`.
pub fn[InElem, InErr, InDone] ChannelInput::from_pull(
  pull : Pull[InElem, InErr],
  done : InDone,
) -> ChannelInput[InElem, InErr, InDone] {
  {
    pull: async fn() -> ChannelStep[InElem, InErr, InDone] noraise {
      match pull.next() {
        Emit(chunk) => Emit(chunk)
        End => Done(done)
        Halt(cause) => Halt(cause)
      }
    },
  }
}

///|
/// Pull the next `ChannelStep[InElem, InErr, InDone]` from this upstream input.
pub async fn[InElem, InErr, InDone] ChannelInput::next(
  self : ChannelInput[InElem, InErr, InDone],
) -> ChannelStep[InElem, InErr, InDone] noraise {
  (self.pull)()
}

///|
/// Pull-driven, scoped, bidirectional conduit that reads `InElem` (with upstream
/// error `InErr` and terminal value `InDone`) and emits `OutElem` (with error `OutErr`
/// and terminal value `OutDone`). All acquired resources and background tasks are
/// attached to the supplied `@Async.AsyncScope`.
pub struct Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  priv open_fn : async (
    @Async.AsyncScope,
    @async.TaskGroup,
    ChannelInput[InElem, InErr, InDone],
  ) -> async () -> ChannelStep[OutElem, OutErr, OutDone] noraise
}

///|
/// Construct a `Channel` from a scoped pull factory.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::from_pull(
  open_fn : async (
    @Async.AsyncScope,
    @async.TaskGroup,
    ChannelInput[InElem, InErr, InDone],
  ) -> async () -> ChannelStep[OutElem, OutErr, OutDone] noraise,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  { open_fn, }
}

///|
/// Open this `Channel` inside `scope` and `group` connected to `input`, returning a
/// `noraise` pull closure that yields `ChannelStep[OutElem, OutErr, OutDone]` values.
pub async fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::to_pull(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
  input : ChannelInput[InElem, InErr, InDone],
) -> (async () -> ChannelStep[OutElem, OutErr, OutDone] noraise) noraise {
  if @async.is_being_cancelled() {
    let cause : @Concurrent.Cause[OutErr] = @Concurrent.Cause::interrupt(
      UserRequested("Channel::to_pull cancelled"),
    )
    return () => Halt(cause)
  }
  if scope.is_closed() {
    let cause : @Concurrent.Cause[OutErr] = @Concurrent.Cause::die({
      message: "cannot open channel: async scope already closed",
      location: "Channel::to_pull",
    })
    return () => Halt(cause)
  }
  match
    (@async.handle_cancellation(() => (self.open_fn)(scope, group, input)) catch {
      err => {
        let cause : @Concurrent.Cause[OutErr] = @Concurrent.Cause::die({
          message: "Channel::to_pull raised: \{@debug.to_string(err)}",
          location: "Channel::to_pull",
        })
        Some(() => Halt(cause))
      }
    }) {
    Some(p) => p
    None => {
      let cause : @Concurrent.Cause[OutErr] = @Concurrent.Cause::interrupt(
        UserRequested("Channel::to_pull cancelled"),
      )
      () => Halt(cause)
    }
  }
}

///|
/// Construct an empty `Channel` that emits nothing and immediately finishes with `Done(())`.
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::empty() -> Channel[
  OutElem,
  InElem,
  OutErr,
  InErr,
  Unit,
  InDone,
] {
  Channel::succeed(())
}

///|
/// Construct a `Channel` that emits nothing and immediately finishes with `Done(done)`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::succeed(
  done : OutDone,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((_scope, _group, _input) => () => Done(done))
}

///|
/// Construct a `Channel` that immediately halts with typed failure `err`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::fail(
  err : OutErr,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::fail_cause(@Concurrent.Cause::fail(err))
}

///|
/// Construct a `Channel` that immediately halts with lossless `@Concurrent.Cause[OutErr]`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::fail_cause(
  cause : @Concurrent.Cause[OutErr],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((_scope, _group, _input) => () => Halt(cause))
}

///|
/// Construct a `Channel` that emits a single element `value` and then completes with `Done(())`.
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::write(
  value : OutElem,
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  Channel::from_pull((_scope, _group, _input) => {
    let emitted : Ref[Bool] = { val: false, }
    () => {
      if emitted.val {
        Done(())
      } else {
        emitted.val = true
        Emit([value])
      }
    }
  })
}

///|
/// Construct a `Channel` that emits a chunk snapshot of `items` (if non-empty)
/// and then completes with `Done(())`.
pub fn[OutElem, InElem, OutErr, InErr, InDone] Channel::write_chunk(
  items : ArrayView[OutElem],
) -> Channel[OutElem, InElem, OutErr, InErr, Unit, InDone] {
  let snapshot = items.to_owned()
  Channel::from_pull((_scope, _group, _input) => {
    let emitted : Ref[Bool] = { val: snapshot.is_empty(), }
    () => {
      if emitted.val {
        Done(())
      } else {
        emitted.val = true
        Emit(snapshot)
      }
    }
  })
}

///|
/// Read a single `ChannelStep[InElem, InErr, InDone]` from upstream input and
/// delegate execution to the continuation channel returned by `on_step`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::read_or_fail(
  on_step : (ChannelStep[InElem, InErr, InDone]) -> Channel[
    OutElem,
    InElem,
    OutErr,
    InErr,
    OutDone,
    InDone,
  ],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let active : Ref[
      (async () -> ChannelStep[OutElem, OutErr, OutDone] noraise)?,
    ] = { val: None, }
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      if @async.is_being_cancelled() {
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("Channel::read_or_fail cancelled"),
          ),
        )
      }
      let pull_fn = match active.val {
        Some(p) => p
        None => {
          let step = input.next()
          let next_ch = on_step(step)
          let p = next_ch.to_pull(scope, group, input)
          active.val = Some(p)
          p
        }
      }
      pull_fn()
    }
  })
}

///|
/// Sequence this `Channel` with a continuation `f` receiving its terminal `OutDone`
/// value once this channel completes cleanly.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, OutDone2, InDone] Channel::flat_map(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : (OutDone) -> Channel[OutElem, InElem, OutErr, InErr, OutDone2, InDone],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone2, InDone] {
  Channel::from_pull((scope, group, input) => {
    let first_pull = self.to_pull(scope, group, input)
    let second_pull : Ref[
      (async () -> ChannelStep[OutElem, OutErr, OutDone2] noraise)?,
    ] = { val: None, }
    async fn() -> ChannelStep[OutElem, OutErr, OutDone2] noraise {
      for ;; {
        match second_pull.val {
          Some(sp) => return sp()
          None =>
            match first_pull() {
              Emit(chunk) => if !chunk.is_empty() { return Emit(chunk) }
              Halt(cause) => return Halt(cause)
              Done(d) => {
                let sp = f(d).to_pull(scope, group, input)
                second_pull.val = Some(sp)
              }
            }
        }
      }
    }
  })
}

///|
/// Transform the terminal `OutDone` value of this `Channel` via `f`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, OutDone2, InDone] Channel::map_done(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : (OutDone) -> OutDone2,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone2, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    async fn() -> ChannelStep[OutElem, OutErr, OutDone2] noraise {
      match up() {
        Emit(chunk) => Emit(chunk)
        Done(d) => Done(f(d))
        Halt(cause) => Halt(cause)
      }
    }
  })
}

///|
/// Transform every emitted output element via `f`, preserving chunk boundaries.
pub fn[OutElem, OutElem2, InElem, OutErr, InErr, OutDone, InDone] Channel::map_out(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : (OutElem) -> OutElem2,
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
                out.push(f(x))
              }
              return Emit(out)
            }
          Done(d) => return Done(d)
          Halt(cause) => return Halt(cause)
        }
      }
    }
  })
}

///|
/// Transform each emitted output chunk via `f : (ArrayView[OutElem]) -> Array[OutElem2]`.
pub fn[OutElem, OutElem2, InElem, OutErr, InErr, OutDone, InDone] Channel::map_out_chunks(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : (ArrayView[OutElem]) -> Array[OutElem2],
) -> Channel[OutElem2, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    async fn() -> ChannelStep[OutElem2, OutErr, OutDone] noraise {
      for ;; {
        match up() {
          Emit(chunk) => {
            let mapped = f(chunk[:])
            if !mapped.is_empty() {
              return Emit(mapped)
            }
          }
          Done(d) => return Done(d)
          Halt(cause) => return Halt(cause)
        }
      }
    }
  })
}

///|
/// Transform typed output failures via `f`, preserving defects, interruptions, and cleanup failures.
pub fn[OutElem, InElem, OutErr, OutErr2, InErr, OutDone, InDone] Channel::map_error(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : (OutErr) -> OutErr2,
) -> Channel[OutElem, InElem, OutErr2, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    async fn() -> ChannelStep[OutElem, OutErr2, OutDone] noraise {
      match up() {
        Emit(chunk) => Emit(chunk)
        Done(d) => Done(d)
        Halt(cause) => Halt(cause.map_error(f))
      }
    }
  })
}

///|
/// Adapt this `Channel` to accept `InElem2` input elements by transforming each
/// incoming element via `f : (InElem2) -> InElem`.
pub fn[OutElem, InElem, InElem2, OutErr, InErr, OutDone, InDone] Channel::contramap_in(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : (InElem2) -> InElem,
) -> Channel[OutElem, InElem2, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let adapted : ChannelInput[InElem, InErr, InDone] = ChannelInput::new(async fn() -> ChannelStep[
      InElem,
      InErr,
      InDone,
    ] noraise {
      match input.next() {
        Emit(chunk) => {
          let out : Array[InElem] = Array(capacity=chunk.length())
          for x in chunk {
            out.push(f(x))
          }
          Emit(out)
        }
        Done(d) => Done(d)
        Halt(cause) => Halt(cause)
      }
    })
    self.to_pull(scope, group, adapted)
  })
}

///|
/// Pipe the output of `self` into the input of `downstream`. Upstream runs in a
/// forked child scope that is closed deterministically as soon as `downstream` finishes or halts.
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
] Channel::pipe_to(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  downstream : Channel[OutElem2, OutElem, OutErr2, OutErr, OutDone2, OutDone],
) -> Channel[OutElem2, InElem, OutErr2, InErr, OutDone2, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up_scope = match scope.fork() {
      Ok(s) => s
      Err(msg) => {
        let cause : @Concurrent.Cause[OutErr2] = @Concurrent.Cause::interrupt(
          UserRequested(msg),
        )
        return () => Halt(cause)
      }
    }
    let up_pull = self.to_pull(up_scope, group, input)
    let up_closed : Ref[Bool] = { val: false, }
    let close_up = async fn(status : @Concurrent.ExitStatus) -> Unit noraise {
      if !up_closed.val {
        up_closed.val = true
        ignore(up_scope.close_sequential(status, 5000))
      }
    }
    let mid_input : ChannelInput[OutElem, OutErr, OutDone] = ChannelInput::new(async fn() -> ChannelStep[
      OutElem,
      OutErr,
      OutDone,
    ] noraise {
      let step = up_pull()
      match step {
        Emit(_) => step
        Done(_) => {
          close_up(Succeeded)
          step
        }
        Halt(cause) => {
          close_up(cause_to_exit_status(cause))
          step
        }
      }
    })
    let down_pull = downstream.to_pull(scope, group, mid_input)
    async fn() -> ChannelStep[OutElem2, OutErr2, OutDone2] noraise {
      let step = down_pull()
      match step {
        Emit(_) => step
        Done(_) => {
          close_up(Succeeded)
          step
        }
        Halt(cause) => {
          close_up(cause_to_exit_status(cause))
          step
        }
      }
    }
  })
}

///|
/// Pipe `self` into `downstream` while guaranteeing that any upstream `Halt(cause)`
/// propagates directly into the composed channel's `OutErr` channel.
pub fn[OutElem, OutElem2, InElem, OutErr, InErr, OutDone, OutDone2, InDone] Channel::pipe_to_or_fail(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  downstream : Channel[OutElem2, OutElem, OutErr, OutErr, OutDone2, OutDone],
) -> Channel[OutElem2, InElem, OutErr, InErr, OutDone2, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up_scope = match scope.fork() {
      Ok(s) => s
      Err(msg) => {
        let cause : @Concurrent.Cause[OutErr] = @Concurrent.Cause::interrupt(
          UserRequested(msg),
        )
        return () => Halt(cause)
      }
    }
    let up_pull = self.to_pull(up_scope, group, input)
    let up_closed : Ref[Bool] = { val: false, }
    let up_halt : Ref[@Concurrent.Cause[OutErr]?] = { val: None, }
    let close_up = async fn(status : @Concurrent.ExitStatus) -> Unit noraise {
      if !up_closed.val {
        up_closed.val = true
        ignore(up_scope.close_sequential(status, 5000))
      }
    }
    let mid_input : ChannelInput[OutElem, OutErr, OutDone] = ChannelInput::new(async fn() -> ChannelStep[
      OutElem,
      OutErr,
      OutDone,
    ] noraise {
      match up_halt.val {
        Some(c) => return Halt(c)
        None => ()
      }
      let step = up_pull()
      match step {
        Emit(_) => step
        Done(_) => {
          close_up(Succeeded)
          step
        }
        Halt(cause) => {
          up_halt.val = Some(cause)
          close_up(cause_to_exit_status(cause))
          step
        }
      }
    })
    let down_pull = downstream.to_pull(scope, group, mid_input)
    async fn() -> ChannelStep[OutElem2, OutErr, OutDone2] noraise {
      match up_halt.val {
        Some(c) => return Halt(c)
        None => ()
      }
      let step = down_pull()
      match up_halt.val {
        Some(c) => {
          close_up(cause_to_exit_status(c))
          return Halt(c)
        }
        None => ()
      }
      match step {
        Emit(_) => step
        Done(_) => {
          close_up(Succeeded)
          step
        }
        Halt(cause) => {
          close_up(cause_to_exit_status(cause))
          step
        }
      }
    }
  })
}

///|
/// Map each emitted element of `self` to a child `Channel` and concatenate all
/// child emissions sequentially. Each child channel runs in its own forked child
/// `AsyncScope` closed deterministically upon completion or failure.
pub fn[OutElem, OutElem2, InElem, OutErr, InErr, OutDone, InDone] Channel::concat_map(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : (OutElem) -> Channel[OutElem2, InElem, OutErr, InErr, Unit, InDone],
) -> Channel[OutElem2, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let outer = self.to_pull(scope, group, input)
    let outer_buf : Ref[Array[OutElem]] = { val: [], }
    let outer_idx : Ref[Int32] = { val: 0, }
    let inner_pull : Ref[
      (async () -> ChannelStep[OutElem2, OutErr, Unit] noraise)?,
    ] = { val: None, }
    let inner_scope : Ref[@Async.AsyncScope?] = { val: None, }
    async fn() -> ChannelStep[OutElem2, OutErr, OutDone] noraise {
      for ;; {
        match inner_pull.val {
          Some(ip) =>
            match ip() {
              Emit(chunk) => if !chunk.is_empty() { return Emit(chunk) }
              Done(_) => {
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
                  inner_pull.val = Some(f(item).to_pull(child, group, input))
                }
                Err(msg) =>
                  return Halt(@Concurrent.Cause::interrupt(UserRequested(msg)))
              }
            } else {
              match outer() {
                Emit(chunk) => {
                  outer_buf.val = chunk
                  outer_idx.val = 0
                }
                Done(d) => return Done(d)
                Halt(cause) => return Halt(cause)
              }
            }
        }
      }
    }
  })
}

///|
/// Attach an exit-aware async finalizer to this channel's `@Async.AsyncScope`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::ensuring(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  finalizer : async (@Concurrent.ExitStatus) -> Result[Unit, String],
  resource~ : String = "Channel::ensuring",
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    ignore(scope.add_finalizer_or_run(resource, finalizer))
    self.to_pull(scope, group, input)
  })
}

///|
/// Defer construction of a `Channel` until it is actually pulled.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::suspend(
  make : () -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let ch = make()
    ch.to_pull(scope, group, input)
  })
}

///|
/// Construct a `Channel` that acquires a resource inside the channel's `@Async.AsyncScope`
/// and uses it to build the inner channel.
pub fn[R, OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::scoped(
  acquire : async (@Async.AsyncScope) -> @Concurrent.Outcome[R, OutErr],
  use_fn : (R) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let inner : Ref[
      (async () -> ChannelStep[OutElem, OutErr, OutDone] noraise)?,
    ] = { val: None, }
    let done : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      if done.val {
        return Halt(
          @Concurrent.Cause::die({
            message: "Channel::scoped pulled after completion",
            location: "Channel::scoped",
          }),
        )
      }
      if inner.val is None {
        let out = match
          (@async.handle_cancellation(() => acquire(scope)) catch {
            err =>
              Some(
                @Concurrent.Outcome::Defect({
                  message: "Channel::scoped acquire raised: \{@debug.to_string(err)}",
                  location: "Channel::scoped",
                }),
              )
          }) {
          Some(o) => o
          None =>
            @Concurrent.Outcome::Interrupted(
              UserRequested("Channel::scoped acquire cancelled"),
            )
        }
        match out {
          Success(r) => inner.val = Some(use_fn(r).to_pull(scope, group, input))
          other => {
            done.val = true
            let cause = match @Concurrent.Exit::from_outcome(other) {
              ExitFailure(c) => c
              ExitSuccess(_) => @Concurrent.Cause::empty()
            }
            return Halt(cause)
          }
        }
      }
      match inner.val {
        Some(step_fn) => {
          let st = step_fn()
          match st {
            Emit(_) => st
            Done(_) | Halt(_) => {
              done.val = true
              st
            }
          }
        }
        None =>
          Halt(
            @Concurrent.Cause::die({
              message: "Channel::scoped missing inner pull",
              location: "Channel::scoped",
            }),
          )
      }
    }
  })
}

///|
/// Acquire a resource with cancellation-shielded `AsyncScope::acquire_release`, run `use_fn(resource)`,
/// and guarantee `release(resource, exit_status)` runs when the channel's scope closes.
pub fn[R, OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::acquire_use_release(
  resource : String,
  acquire : async () -> @Concurrent.Outcome[R, OutErr],
  release : async (R, @Concurrent.ExitStatus) -> Result[Unit, String],
  use_fn : (R) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  cleanup_timeout_ms~ : Int32 = 5000,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::scoped(
    scope => {
      scope.acquire_release(resource, acquire, release, cleanup_timeout_ms~)
    },
    use_fn,
  )
}

///|
/// Recover from typed domain failures (`Cause::first_failure()`) by switching to `recover(err)`.
/// Defects and interrupts are preserved without invoking `recover`.
pub fn[OutElem, InElem, OutErr, OutErr2, InErr, OutDone, InDone] Channel::catch_all(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  recover : (OutErr) -> Channel[
    OutElem,
    InElem,
    OutErr2,
    InErr,
    OutDone,
    InDone,
  ],
) -> Channel[OutElem, InElem, OutErr2, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let primary = self.to_pull(scope, group, input)
    let fallback : Ref[
      (async () -> ChannelStep[OutElem, OutErr2, OutDone] noraise)?,
    ] = { val: None, }
    async fn() -> ChannelStep[OutElem, OutErr2, OutDone] noraise {
      match fallback.val {
        Some(fb) => fb()
        None =>
          match primary() {
            Emit(chunk) => Emit(chunk)
            Done(d) => Done(d)
            Halt(cause) =>
              match cause.first_failure() {
                Some(err) => {
                  let next_pull = recover(err).to_pull(scope, group, input)
                  fallback.val = Some(next_pull)
                  next_pull()
                }
                None => Halt(recast_non_fail_cause(cause))
              }
          }
      }
    }
  })
}

///|
/// Fall back to `fallback()` when `self` halts with a typed domain failure.
pub fn[OutElem, InElem, OutErr, OutErr2, InErr, OutDone, InDone] Channel::or_else(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  fallback : () -> Channel[OutElem, InElem, OutErr2, InErr, OutDone, InDone],
) -> Channel[OutElem, InElem, OutErr2, InErr, OutDone, InDone] {
  self.catch_all(_ => fallback())
}

///|
/// Lift a `Stream[A, E]` into a `Channel` that emits the stream's chunks and finishes with `Done(())`.
pub fn[A, InElem, E, InErr, InDone] Channel::from_stream(
  stream : Stream[A, E],
) -> Channel[A, InElem, E, InErr, Unit, InDone] {
  Channel::from_pull((scope, group, _input) => {
    let pull = stream.to_pull(scope, group)
    async fn() -> ChannelStep[A, E, Unit] noraise {
      match pull.next() {
        Emit(chunk) => Emit(chunk)
        End => Done(())
        Halt(cause) => Halt(cause)
      }
    }
  })
}

///|
/// Convert a source `Channel[A, Unit, E, Unit, Unit, Unit]` into a `Stream[A, E]`.
pub fn[A, E] Channel::to_stream(
  self : Channel[A, Unit, E, Unit, Unit, Unit],
) -> Stream[A, E] {
  Stream::from_pull((scope, group) => {
    let pull_fn = self.to_pull(scope, group, ChannelInput::empty(()))
    let done : Ref[Bool] = { val: false, }
    Pull::new(() => {
      if done.val {
        return End
      }
      match pull_fn() {
        Emit(chunk) => Emit(chunk)
        Done(_) => {
          done.val = true
          End
        }
        Halt(cause) => {
          done.val = true
          Halt(cause)
        }
      }
    })
  })
}

///|
/// Convert a terminal consumer `Channel[Unit, In, E, E, Out, Unit]` into a `Sink[Out, In, E]`.
pub fn[Out, In, E] Channel::to_sink(
  self : Channel[Unit, In, E, E, Out, Unit],
) -> Sink[Out, In, E] {
  Sink::new((pull, scope) => {
    if @async.is_being_cancelled() {
      return @Concurrent.Outcome::Interrupted(
        UserRequested("Channel::to_sink cancelled"),
      )
    }
    let ch_scope = match scope.fork() {
      Ok(s) => s
      Err(msg) => return @Concurrent.Outcome::Interrupted(UserRequested(msg))
    }
    let result_ref : Ref[@Concurrent.Outcome[Out, E]] = {
      val: @Concurrent.Outcome::Interrupted(
        UserRequested("Channel::to_sink cancelled"),
      ),
    }
    let cleanup_ref : Ref[Array[@Concurrent.CleanupFailure]] = { val: [], }
    let _ = @async.handle_cancellation(() => {
      @async.with_task_group(group => {
        let body = @async.handle_cancellation(() => {
          let input = ChannelInput::from_pull(pull, ())
          let step_fn = self.to_pull(ch_scope, group, input)
          for ;; {
            match step_fn() {
              Emit(_) => ()
              Done(out) => {
                result_ref.val = @Concurrent.Outcome::Success(out)
                break
              }
              Halt(cause) => {
                result_ref.val = @Concurrent.Outcome::from_cause(cause)
                break
              }
            }
          }
        }) catch {
          err => {
            result_ref.val = @Concurrent.Outcome::Defect({
              message: "Channel::to_sink raised: \{@debug.to_string(err)}",
              location: "Channel::to_sink",
            })
            Some(())
          }
        }
        if body is None {
          result_ref.val = @Concurrent.Outcome::Interrupted(
            UserRequested("Channel::to_sink cancelled"),
          )
        }
        cleanup_ref.val = ch_scope.close_sequential(
          result_ref.val.exit_status(),
          5000,
        )
      })
    }) catch {
      err => {
        if result_ref.val.is_success() {
          result_ref.val = @Concurrent.Outcome::Defect({
            message: "Channel::to_sink group raised: \{@debug.to_string(err)}",
            location: "Channel::to_sink",
          })
        }
        Some(())
      }
    }
    if !ch_scope.is_closed() {
      let extra = ch_scope.close_sequential(result_ref.val.exit_status(), 5000)
      for cf in extra {
        cleanup_ref.val.push(cf)
      }
    }
    result_ref.val.attach_cleanup_failures(
      cleanup_ref.val[:],
      location="Channel::to_sink",
    )
  })
}

///|
/// Construct a `Channel` reading elements from a `@State.Dequeue[A, E]` until
/// `Done`, `Failed(cause)`, or `Interrupted(reason)`.
pub fn[A, InElem, E, InErr, InDone] Channel::from_queue(
  dequeue : @State.Dequeue[A, E],
) -> Channel[A, InElem, E, InErr, Unit, InDone] {
  Channel::from_pull((_scope, _group, _input) => {
    let done : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[A, E, Unit] noraise {
      if done.val {
        return Done(())
      }
      if @async.is_being_cancelled() {
        done.val = true
        return Halt(
          @Concurrent.Cause::interrupt(
            UserRequested("Channel::from_queue cancelled"),
          ),
        )
      }
      match dequeue.take() {
        Value(v) => Emit([v])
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
/// Run a closed `Channel` to completion inside a fresh managed `AsyncScope` and
/// `TaskGroup`, discarding emitted elements and returning its terminal `OutDone` value.
pub async fn[OutElem, OutErr, OutDone] Channel::run_drain(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
) -> @Concurrent.Outcome[OutDone, OutErr] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("Channel::run_drain cancelled before start"),
    )
  }
  let scope = @Async.AsyncScope::new()
  let primary_ref : Ref[@Concurrent.Outcome[OutDone, OutErr]] = {
    val: @Concurrent.Outcome::Interrupted(
      UserRequested("Channel::run_drain cancelled"),
    ),
  }
  let cleanup_ref : Ref[Array[@Concurrent.CleanupFailure]] = { val: [], }
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let body = @async.handle_cancellation(() => {
        let step_fn = self.to_pull(scope, group, ChannelInput::empty(()))
        for ;; {
          match step_fn() {
            Emit(_) => ()
            Done(d) => {
              primary_ref.val = @Concurrent.Outcome::Success(d)
              break
            }
            Halt(cause) => {
              primary_ref.val = @Concurrent.Outcome::from_cause(cause)
              break
            }
          }
        }
      }) catch {
        err => {
          primary_ref.val = @Concurrent.Outcome::Defect({
            message: "Channel::run_drain raised: \{@debug.to_string(err)}",
            location: "Channel::run_drain",
          })
          Some(())
        }
      }
      if body is None {
        primary_ref.val = @Concurrent.Outcome::Interrupted(
          UserRequested("Channel::run_drain cancelled"),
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
          message: "Channel::run_drain group raised: \{@debug.to_string(err)}",
          location: "Channel::run_drain",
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
    location="Channel::run_drain",
  )
}

///|
/// Run a closed `Channel` to completion inside a fresh managed `AsyncScope` and
/// `TaskGroup`, collecting all emitted elements alongside the terminal `OutDone` value.
pub async fn[OutElem, OutErr, OutDone] Channel::run_collect(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
) -> @Concurrent.Outcome[(Array[OutElem], OutDone), OutErr] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("Channel::run_collect cancelled before start"),
    )
  }
  let scope = @Async.AsyncScope::new()
  let primary_ref : Ref[@Concurrent.Outcome[(Array[OutElem], OutDone), OutErr]] = {
    val: @Concurrent.Outcome::Interrupted(
      UserRequested("Channel::run_collect cancelled"),
    ),
  }
  let cleanup_ref : Ref[Array[@Concurrent.CleanupFailure]] = { val: [], }
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let body = @async.handle_cancellation(() => {
        let collected : Array[OutElem] = []
        let step_fn = self.to_pull(scope, group, ChannelInput::empty(()))
        for ;; {
          match step_fn() {
            Emit(chunk) =>
              for x in chunk {
                collected.push(x)
              }
            Done(d) => {
              primary_ref.val = @Concurrent.Outcome::Success((collected, d))
              break
            }
            Halt(cause) => {
              primary_ref.val = @Concurrent.Outcome::from_cause(cause)
              break
            }
          }
        }
      }) catch {
        err => {
          primary_ref.val = @Concurrent.Outcome::Defect({
            message: "Channel::run_collect raised: \{@debug.to_string(err)}",
            location: "Channel::run_collect",
          })
          Some(())
        }
      }
      if body is None {
        primary_ref.val = @Concurrent.Outcome::Interrupted(
          UserRequested("Channel::run_collect cancelled"),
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
          message: "Channel::run_collect group raised: \{@debug.to_string(err)}",
          location: "Channel::run_collect",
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
    location="Channel::run_collect",
  )
}

///|
let upstream_failure_location : String = "Channel::upstream_failure"

///|
priv struct StoredUpstreamCause {
  non_fail_reasons : Array[@Concurrent.Reason[Unit]]
  has_fail : Bool
  rendered : String
}

///|
let next_upstream_failure_id : Ref[UInt64] = { val: 1UL, }

///|
let upstream_failure_store : Map[UInt64, StoredUpstreamCause] = Map([])

///|
let upstream_failure_order : @deque.Deque[UInt64] = @deque.Deque([])

///|
fn store_upstream_cause(entry : StoredUpstreamCause) -> UInt64 {
  let id = next_upstream_failure_id.val
  next_upstream_failure_id.val = id + 1UL
  upstream_failure_store[id] = entry
  upstream_failure_order.push_back(id)
  if upstream_failure_order.length() > 1024 {
    match upstream_failure_order.pop_front() {
      Some(old_id) => upstream_failure_store.remove(old_id)
      None => ()
    }
  }
  id
}

///|
fn parse_upstream_failure_id(message : String) -> UInt64? {
  let mut started = false
  let mut id : UInt64 = 0UL
  let mut digits = 0
  for ch in message {
    if !started {
      if ch != '#' {
        return None
      }
      started = true
      continue
    }
    if ch == ':' {
      return if digits > 0 { Some(id) } else { None }
    }
    if ch >= '0' && ch <= '9' {
      id = id * 10UL + (ch.to_int() - '0'.to_int()).to_uint64()
      digits = digits + 1
    } else {
      return None
    }
  }
  if started && digits > 0 {
    Some(id)
  } else {
    None
  }
}

///|
fn[E] is_upstream_failure_reason(reason : @Concurrent.Reason[E]) -> Bool {
  match reason {
    Die(d) => d.location == upstream_failure_location
    _ => false
  }
}

///|
/// Return `true` when `cause` contains an encoded upstream channel failure
/// defect created by `Channel::upstream_failure_to_defect`.
pub fn[E] Channel::has_upstream_failure(cause : @Concurrent.Cause[E]) -> Bool {
  for reason in cause.reasons {
    if is_upstream_failure_reason(reason) {
      return true
    }
  }
  false
}

///|
/// Hide upstream `Halt(cause)` failures from downstream error handlers by
/// re-encoding them as a tagged `Defect`, while passing `Emit` chunks and clean
/// `End` through unchanged. Supply an optional `slot` to losslessly recover
/// typed `Fail(E)` values via `Channel::unwrap_upstream_failure`.
pub fn[A, E, E2] Channel::upstream_failure_to_defect(
  pull : Pull[A, E],
  slot? : Ref[@Concurrent.Cause[E]?],
  render? : (E) -> String,
) -> Pull[A, E2] {
  Pull::new(() => {
    match pull.next() {
      Emit(chunk) => Emit(chunk)
      End => End
      Halt(cause) => {
        match slot {
          Some(r) => r.val = Some(cause)
          None => ()
        }
        let non_fail_reasons : Array[@Concurrent.Reason[Unit]] = []
        let mut has_fail = false
        let mut rendered = "upstream failure"
        for reason in cause.reasons {
          match reason {
            Fail(e) => {
              has_fail = true
              match render {
                Some(f) => rendered = f(e)
                None => ()
              }
            }
            Die(d) => non_fail_reasons.push(Die(d))
            Interrupt(c) => non_fail_reasons.push(Interrupt(c))
            Cleanup(cf) => non_fail_reasons.push(Cleanup(cf))
          }
        }
        let id = store_upstream_cause({ non_fail_reasons, has_fail, rendered, })
        Halt(
          @Concurrent.Cause::die({
            message: "#\{id}:\{rendered}",
            location: upstream_failure_location,
          }),
        )
      }
    }
  })
}

///|
/// Unwrap any encoded upstream failure defects in `cause` back into their
/// original cause reasons (using `slot` when supplied for typed `Fail(E)`
/// recovery, and restoring `Die`/`Interrupt`/`Cleanup` reasons directly).
pub fn[E] Channel::unwrap_upstream_failure(
  cause : @Concurrent.Cause[E],
  slot? : Ref[@Concurrent.Cause[E]?],
) -> @Concurrent.Cause[E] {
  if !Channel::has_upstream_failure(cause) {
    return cause
  }
  let out : Array[@Concurrent.Reason[E]] = []
  for reason in cause.reasons {
    match reason {
      Die(d) if d.location == upstream_failure_location =>
        match slot {
          Some(r) if r.val is Some(orig) =>
            for orig_r in orig.reasons {
              out.push(orig_r)
            }
          _ =>
            match parse_upstream_failure_id(d.message) {
              Some(id) =>
                match upstream_failure_store.get(id) {
                  Some(stored) => {
                    for nr in stored.non_fail_reasons {
                      match nr {
                        Die(inner_d) => out.push(Die(inner_d))
                        Interrupt(c) => out.push(Interrupt(c))
                        Cleanup(cf) => out.push(Cleanup(cf))
                        Fail(_) => ()
                      }
                    }
                    if stored.has_fail || stored.non_fail_reasons.is_empty() {
                      out.push(
                        Die({
                          message: stored.rendered,
                          location: "Channel::unwrap_upstream_failure",
                        }),
                      )
                    }
                  }
                  None =>
                    out.push(
                      Die({
                        message: d.message,
                        location: "Channel::unwrap_upstream_failure",
                      }),
                    )
                }
              None =>
                out.push(
                  Die({
                    message: d.message,
                    location: "Channel::unwrap_upstream_failure",
                  }),
                )
            }
        }
      other => out.push(other)
    }
  }
  { reasons: out, }
}

///|
/// Run `action` and restore any encoded upstream failure defects in its failure
/// cause via `Channel::unwrap_upstream_failure`.
pub async fn[A, E] Channel::restore_upstream_failure(
  action : async () -> @Concurrent.Outcome[A, E],
  slot? : Ref[@Concurrent.Cause[E]?],
) -> @Concurrent.Outcome[A, E] noraise {
  match run_guarded("Channel::restore_upstream_failure", action) {
    Success(v) => @Concurrent.Outcome::Success(v)
    other =>
      @Concurrent.Outcome::from_cause(
        Channel::unwrap_upstream_failure(other.to_cause(), slot?),
      )
  }
}

///|
/// Construct a `Channel` by inspecting the active `@Layer.Context` when opened.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::context_with(
  f : (@Layer.Context) -> Channel[
    OutElem,
    InElem,
    OutErr,
    InErr,
    OutDone,
    InDone,
  ],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let inner = f(active_context())
    inner.to_pull(scope, group, input)
  })
}

///|
/// Provide a `@Layer.Context` to this `Channel`, merging its services into the
/// active context for both opening and every subsequent pull step.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::provide_context(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  context : @Layer.Context,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let merged = active_context().merge(context)
    let step_fn = with_context_noraise(merged, () => {
      self.to_pull(scope, group, input)
    })
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      with_context_noraise(merged, step_fn)
    }
  })
}

///|
/// Provide a concrete typed service for `tag` to this `Channel`.
pub fn[S, OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::provide_service(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  tag : @Layer.ServiceTag[S],
  service : S,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.provide_context(@Layer.Context::make(tag, service))
}

///|
/// Evaluate `effect` when this `Channel` opens to acquire a typed service for
/// `tag`, and provide that service to `self`. If `effect` fails, the channel
/// halts with its cause.
pub fn[S, OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::provide_service_effect(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  tag : @Layer.ServiceTag[S],
  effect : async () -> @Concurrent.Outcome[S, OutErr],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let outer = active_context()
    match
      with_context_noraise(outer, () => {
        run_guarded("Channel::provide_service_effect", effect)
      }) {
      Success(svc) => {
        let merged = outer.add(tag, svc)
        let step_fn = with_context_noraise(merged, () => {
          self.to_pull(scope, group, input)
        })
        async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
          with_context_noraise(merged, step_fn)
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
/// Build `layer` inside this `Channel`'s `@Async.AsyncScope` and provide its
/// resulting services to `self`. Pass `local_=true` to build with a fresh
/// isolated `@Layer.MemoMap`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::provide(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  layer : @Layer.Layer[OutErr],
  local_~ : Bool = false,
  memo? : @Layer.MemoMap,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let outer = active_context()
    let exit = if local_ {
      layer.build_with_memo_map(@Layer.MemoMap::new(), scope, input=outer)
    } else {
      layer.build_scoped(scope, memo?, input=outer)
    }
    match exit {
      ExitSuccess(built) => {
        let merged = outer.merge(built)
        let step_fn = with_context_noraise(merged, () => {
          self.to_pull(scope, group, input)
        })
        async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
          with_context_noraise(merged, step_fn)
        }
      }
      ExitFailure(cause) => () => Halt(cause)
    }
  })
}

///|
/// Transform the active `@Layer.Context` with `f` before opening and pulling
/// this `Channel`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::update_context(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : (@Layer.Context) -> @Layer.Context,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let next = f(active_context())
    let step_fn = with_context_noraise(next, () => {
      self.to_pull(scope, group, input)
    })
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      with_context_noraise(next, step_fn)
    }
  })
}

///|
/// Update the service bound to `tag` in the active `@Layer.Context` via `f`
/// before opening and pulling this `Channel`.
pub fn[S, OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::update_service(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  tag : @Layer.ServiceTag[S],
  f : (S) -> S,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.update_context(ctx => ctx.update(tag, f))
}

///|
/// Run a source `Channel` of `Bytes` chunks and concatenate them into a single
/// `Bytes` buffer (Effect v4 `Channel.mkUint8Array` parity).
pub async fn[OutErr, OutDone] Channel::mk_uint8_array(
  self : Channel[Bytes, Unit, OutErr, Unit, OutDone, Unit],
) -> @Concurrent.Outcome[Bytes, OutErr] noraise {
  let buf = Buffer()
  self
  .run_fold((), (_acc, chunk) => buf.write_bytesview(chunk))
  .map(_ => buf.to_bytes())
}
