/// - **Overlay**: raii-async — Effect v4 parity `Channel` error recovery, scheduling, concurrency, text codecs, buffering, lifecycle hooks, and runners.

///|
/// Recover from any `@Concurrent.Cause[OutErr]` halt by switching to `recover(cause)`.
pub fn[OutElem, InElem, OutErr, OutErr2, InErr, OutDone, InDone] Channel::catch_cause(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  recover : (@Concurrent.Cause[OutErr]) -> Channel[
    OutElem,
    InElem,
    OutErr2,
    InErr,
    OutDone,
    InDone,
  ],
) -> Channel[OutElem, InElem, OutErr2, InErr, OutDone, InDone] {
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
    let up = self.to_pull(up_scope, group, input)
    let fb : Ref[(async () -> ChannelStep[OutElem, OutErr2, OutDone] noraise)?] = {
      val: None,
    }
    async fn() -> ChannelStep[OutElem, OutErr2, OutDone] noraise {
      for ;; {
        match fb.val {
          Some(fp) => return fp()
          None =>
            match up() {
              Emit(chunk) => if !chunk.is_empty() { return Emit(chunk) }
              Done(d) => {
                ignore(up_scope.close_sequential(Succeeded, 5000))
                return Done(d)
              }
              Halt(cause) => {
                ignore(
                  up_scope.close_sequential(cause_to_exit_status(cause), 5000),
                )
                fb.val = Some(recover(cause).to_pull(scope, group, input))
              }
            }
        }
      }
    }
  })
}

///|
/// Recover from a `@Concurrent.Defect` halt by switching to `recover(defect)`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::catch_defect(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  recover : (@Concurrent.Defect) -> Channel[
    OutElem,
    InElem,
    OutErr,
    InErr,
    OutDone,
    InDone,
  ],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.catch_cause(cause => {
    match cause.find_die() {
      Some(defect) => recover(defect)
      None => Channel::fail_cause(cause)
    }
  })
}

///|
/// Observe any halt `@Concurrent.Cause[OutErr]` asynchronously before re-halting.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::tap_cause(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : async (@Concurrent.Cause[OutErr]) -> @Concurrent.Outcome[Unit, OutErr],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      match up() {
        Emit(chunk) => Emit(chunk)
        Done(d) => Done(d)
        Halt(cause) =>
          match run_guarded("Channel::tap_cause", () => f(cause)) {
            Success(_) => Halt(cause)
            other => Halt(cause.combine(other.to_cause()))
          }
      }
    }
  })
}

///|
/// Recover from halts whose cause satisfies `pred` by switching to `recover(cause)`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::catch_cause_if(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  pred : (@Concurrent.Cause[OutErr]) -> Bool,
  recover : (@Concurrent.Cause[OutErr]) -> Channel[
    OutElem,
    InElem,
    OutErr,
    InErr,
    OutDone,
    InDone,
  ],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.catch_cause(cause => {
    if pred(cause) {
      recover(cause)
    } else {
      Channel::fail_cause(cause)
    }
  })
}

///|
/// Recover from halts when `pf(cause)` returns `Some(fallback)`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::catch_cause_filter(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  pf : (@Concurrent.Cause[OutErr]) -> Channel[
    OutElem,
    InElem,
    OutErr,
    InErr,
    OutDone,
    InDone,
  ]?,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.catch_cause(cause => {
    match pf(cause) {
      Some(ch) => ch
      None => Channel::fail_cause(cause)
    }
  })
}

///|
/// Observe typed failures `OutErr` via `f` without altering the error channel.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::tap_error(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  f : (OutErr) -> Unit,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      match up() {
        Emit(chunk) => Emit(chunk)
        Done(d) => Done(d)
        Halt(cause) => {
          match cause.find_fail() {
            Some(err) => f(err)
            None => ()
          }
          Halt(cause)
        }
      }
    }
  })
}

///|
/// Recover from typed failures satisfying `pred` by switching to `recover(err)`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::catch_if(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  pred : (OutErr) -> Bool,
  recover : (OutErr) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.catch_all(err => {
    if pred(err) {
      recover(err)
    } else {
      Channel::fail(err)
    }
  })
}

///|
/// Recover from typed failures when `pf(err)` returns `Some(fallback)`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::catch_filter(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  pf : (OutErr) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone]?,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.catch_all(err => {
    match pf(err) {
      Some(ch) => ch
      None => Channel::fail(err)
    }
  })
}

///|
/// Promote typed failures `OutErr` into defects so the error type can change freely.
pub fn[OutElem, InElem, OutErr, OutErr2, InErr, OutDone, InDone] Channel::or_die(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  render~ : (OutErr) -> String = _ => "Channel::or_die failure",
) -> Channel[OutElem, InElem, OutErr2, InErr, OutDone, InDone] {
  self.catch_all(err => Channel::die(render(err), location="Channel::or_die"))
}

///|
/// Ignore typed failures `OutErr`, completing cleanly with `Done(())` on failure
/// while preserving defects and interruptions.
pub fn[OutElem, InElem, OutErr, OutErr2, InErr, InDone] Channel::ignore(
  self : Channel[OutElem, InElem, OutErr, InErr, Unit, InDone],
) -> Channel[OutElem, InElem, OutErr2, InErr, Unit, InDone] {
  self.catch_all(_ => Channel::empty())
}

///|
/// Ignore all halt causes (failures, defects, interruptions), completing cleanly
/// with `Done(())`.
pub fn[OutElem, InElem, OutErr, OutErr2, InErr, InDone] Channel::ignore_cause(
  self : Channel[OutElem, InElem, OutErr, InErr, Unit, InDone],
) -> Channel[OutElem, InElem, OutErr2, InErr, Unit, InDone] {
  self.catch_cause(_ => Channel::empty())
}

///|
/// Repeat this `Channel` according to `@Schedule.StepSchedule` on clean completion.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, Out, InDone] Channel::repeat(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  schedule : @Schedule.StepSchedule[Out, OutDone],
  clock? : @Async.AsyncClock,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let clk = match clock {
      Some(c) => c
      None => @Async.AsyncClock::live()
    }
    let driver = schedule.to_driver()
    let active_scope : Ref[@Async.AsyncScope?] = { val: None, }
    let active_pull : Ref[
      (async () -> ChannelStep[OutElem, OutErr, OutDone] noraise)?,
    ] = { val: None, }
    let open_next = async fn() -> @Concurrent.Cause[OutErr]? noraise {
      match scope.fork() {
        Ok(child) => {
          active_scope.val = Some(child)
          active_pull.val = Some(self.to_pull(child, group, input))
          None
        }
        Err(msg) => Some(@Concurrent.Cause::interrupt(UserRequested(msg)))
      }
    }
    let close_cur = async fn(status : @Concurrent.ExitStatus) -> Unit noraise {
      active_pull.val = None
      match active_scope.val {
        Some(sc) => {
          active_scope.val = None
          ignore(sc.close_sequential(status, 5000))
        }
        None => ()
      }
    }
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      for ;; {
        match active_pull.val {
          None =>
            match open_next() {
              Some(c) => return Halt(c)
              None => ()
            }
          Some(p) =>
            match p() {
              Emit(chunk) => if !chunk.is_empty() { return Emit(chunk) }
              Halt(cause) => {
                close_cur(cause_to_exit_status(cause))
                return Halt(cause)
              }
              Done(d) => {
                close_cur(Succeeded)
                match driver.step(clk.now_ms(), d) {
                  Done(_) => return Done(d)
                  Continue(_, delay_ms) => {
                    if delay_ms > 0L {
                      ignore(clk.sleep(@Concurrent.Duration::millis(delay_ms)))
                    }
                    if @async.is_being_cancelled() {
                      return Halt(
                        @Concurrent.Cause::interrupt(
                          UserRequested("Channel::repeat cancelled"),
                        ),
                      )
                    }
                  }
                }
              }
            }
        }
      }
    }
  })
}

///|
/// Repeat this `Channel` indefinitely until it halts or is cancelled.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::forever(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.repeat(@Schedule.StepSchedule::forever())
}

///|
/// Retry this `Channel` on typed failures `OutErr` according to `schedule`.
/// Defects and pure interruptions never retry; a typed failure next to an
/// interruption does (Effect's `findRecoverableError`).
pub fn[OutElem, InElem, OutErr, InErr, OutDone, Out, InDone] Channel::retry(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  schedule : @Schedule.StepSchedule[Out, OutErr],
  clock? : @Async.AsyncClock,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let clk = match clock {
      Some(c) => c
      None => @Async.AsyncClock::live()
    }
    // Effect resets the schedule as soon as an element passes through again
    let driver : Ref[@Schedule.StepDriver[Out, OutErr]] = {
      val: schedule.to_driver(),
    }
    let retried : Ref[Bool] = { val: false, }
    let active_scope : Ref[@Async.AsyncScope?] = { val: None, }
    let active_pull : Ref[
      (async () -> ChannelStep[OutElem, OutErr, OutDone] noraise)?,
    ] = { val: None, }
    let open_next = async fn() -> @Concurrent.Cause[OutErr]? noraise {
      match scope.fork() {
        Ok(child) => {
          active_scope.val = Some(child)
          active_pull.val = Some(self.to_pull(child, group, input))
          None
        }
        Err(msg) => Some(@Concurrent.Cause::interrupt(UserRequested(msg)))
      }
    }
    let close_cur = async fn(status : @Concurrent.ExitStatus) -> Unit noraise {
      active_pull.val = None
      match active_scope.val {
        Some(sc) => {
          active_scope.val = None
          ignore(sc.close_sequential(status, 5000))
        }
        None => ()
      }
    }
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      for ;; {
        match active_pull.val {
          None =>
            match open_next() {
              Some(c) => return Halt(c)
              None => ()
            }
          Some(p) =>
            match p() {
              Emit(chunk) =>
                if !chunk.is_empty() {
                  if retried.val {
                    retried.val = false
                    driver.val = schedule.to_driver()
                  }
                  return Emit(chunk)
                }
              Done(d) => {
                close_cur(Succeeded)
                return Done(d)
              }
              Halt(cause) => {
                close_cur(cause_to_exit_status(cause))
                // Effect's findRecoverableError: a defect is never retried; a
                // typed failure is retried even next to an interruption,
                // unless this fiber itself is being cancelled
                if cause.has_dies() || @async.is_being_cancelled() {
                  return Halt(cause)
                }
                match cause.find_fail() {
                  None => return Halt(cause)
                  Some(err) =>
                    match driver.val.step(clk.now_ms(), err) {
                      Done(_) => return Halt(cause)
                      Continue(_, delay_ms) => {
                        retried.val = true
                        if delay_ms > 0L {
                          ignore(
                            clk.sleep(@Concurrent.Duration::millis(delay_ms)),
                          )
                        }
                        if @async.is_being_cancelled() {
                          return Halt(
                            @Concurrent.Cause::interrupt(
                              UserRequested("Channel::retry cancelled"),
                            ),
                          )
                        }
                      }
                    }
                }
              }
            }
        }
      }
    }
  })
}

///|
/// Space emitted elements of `self` according to `@Schedule.StepSchedule`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, Out, InDone] Channel::schedule(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  schedule : @Schedule.StepSchedule[Out, OutElem],
  clock? : @Async.AsyncClock,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let clk = match clock {
      Some(c) => c
      None => @Async.AsyncClock::live()
    }
    let up = self.to_pull(scope, group, input)
    let driver = schedule.to_driver()
    let buf : Ref[Array[OutElem]] = { val: [], }
    let idx : Ref[Int32] = { val: 0, }
    let finished : Ref[Bool] = { val: false, }
    let saved_done : Ref[OutDone?] = { val: None, }
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      for ;; {
        if finished.val {
          match saved_done.val {
            Some(d) => return Done(d)
            None =>
              match up() {
                Emit(_) => ()
                Done(d) => {
                  saved_done.val = Some(d)
                  return Done(d)
                }
                Halt(c) => return Halt(c)
              }
          }
        }
        if idx.val < buf.val.length() {
          let elem = buf.val[idx.val]
          idx.val = idx.val + 1
          match driver.step(clk.now_ms(), elem) {
            Done(_) => {
              finished.val = true
              return Emit([elem])
            }
            Continue(_, delay_ms) => {
              if delay_ms > 0L {
                ignore(clk.sleep(@Concurrent.Duration::millis(delay_ms)))
              }
              if @async.is_being_cancelled() {
                return Halt(
                  @Concurrent.Cause::interrupt(
                    UserRequested("Channel::schedule cancelled"),
                  ),
                )
              }
              return Emit([elem])
            }
          }
        } else {
          match up() {
            Emit(chunk) => {
              buf.val = chunk
              idx.val = 0
            }
            Done(d) => {
              finished.val = true
              saved_done.val = Some(d)
              return Done(d)
            }
            Halt(c) => return Halt(c)
          }
        }
      }
    }
  })
}

///|
/// Combine two closed-input channels with stateful async pull logic.
pub fn[A, B, C, S, E] Channel::combine(
  self : Channel[A, Unit, E, Unit, Unit, Unit],
  other : Channel[B, Unit, E, Unit, Unit, Unit],
  initial : S,
  step : async (S, Pull[A, E], Pull[B, E]) -> @Concurrent.Outcome[(C, S)?, E],
) -> Channel[C, Unit, E, Unit, Unit, Unit] {
  Channel::from_stream(
    self.to_stream().combine(other.to_stream(), initial, step),
  )
}

///|
/// Switch to the latest inner channel produced by `f` for each element of `self`,
/// cancelling the previous inner channel immediately.
pub fn[A, B, E] Channel::switch_map(
  self : Channel[A, Unit, E, Unit, Unit, Unit],
  f : (A) -> Channel[B, Unit, E, Unit, Unit, Unit],
  max_concurrency~ : Int32 = 16,
  buffer_size~ : Int32 = 16,
) -> Channel[B, Unit, E, Unit, Unit, Unit] {
  Channel::from_stream(
    self
    .to_stream()
    .switch_map(x => f(x).to_stream(), max_concurrency~, buffer_size~),
  )
}

///|
/// Concurrently merge two closed-input channels, emitting elements as they arrive.
pub fn[A, E] Channel::merge(
  self : Channel[A, Unit, E, Unit, Unit, Unit],
  other : Channel[A, Unit, E, Unit, Unit, Unit],
  buffer_size~ : Int32 = 16,
) -> Channel[A, Unit, E, Unit, Unit, Unit] {
  Channel::from_stream(self.to_stream().merge(other.to_stream(), buffer_size~))
}

///|
/// Concurrently merge all closed-input channels in `channels`.
pub fn[A, E] Channel::merge_all(
  channels : ArrayView[Channel[A, Unit, E, Unit, Unit, Unit]],
  buffer_size~ : Int32 = 16,
) -> Channel[A, Unit, E, Unit, Unit, Unit] {
  let streams : Array[Stream[A, E]] = Array(capacity=channels.length())
  for ch in channels {
    streams.push(ch.to_stream())
  }
  Channel::from_stream(Stream::merge_all(streams[:], buffer_size~))
}

///|
/// Concurrently run async `effect` alongside `self`, discarding its success
/// value and halting if either `self` or `effect` fails.
pub fn[A, B, E] Channel::merge_async(
  self : Channel[A, Unit, E, Unit, Unit, Unit],
  effect : async () -> @Concurrent.Outcome[B, E],
) -> Channel[A, Unit, E, Unit, Unit, Unit] {
  Channel::from_stream(self.to_stream().merge_async(effect))
}

///|
/// Split a `Channel` of `String` chunks on `\n` / `\r\n` line boundaries.
pub fn[InElem, OutErr, InErr, OutDone, InDone] Channel::split_lines(
  self : Channel[String, InElem, OutErr, InErr, OutDone, InDone],
) -> Channel[String, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    let carry : Ref[String] = { val: "", }
    let done_val : Ref[OutDone?] = { val: None, }
    async fn() -> ChannelStep[String, OutErr, OutDone] noraise {
      match done_val.val {
        Some(d) => return Done(d)
        None => ()
      }
      for ;; {
        match up() {
          Emit(chunk) => {
            let lines : Array[String] = []
            for piece in chunk {
              let combined = carry.val + piece
              let buf = StringBuilder()
              let mut i : Int32 = 0
              let len = combined.length()
              while i < len {
                let code = combined[i]
                if code == '\n'.to_int().to_uint16() {
                  let raw = buf.to_string()
                  let line = if raw.length() > 0 &&
                    raw[raw.length() - 1] == '\r'.to_int().to_uint16() {
                    raw[:raw.length() - 1].to_owned()
                  } else {
                    raw
                  }
                  lines.push(line)
                  buf.reset()
                } else {
                  buf.write_char(code.to_int().unsafe_to_char())
                }
                i = i + 1
              }
              carry.val = buf.to_string()
            }
            if !lines.is_empty() {
              return Emit(lines)
            }
          }
          Done(d) => {
            done_val.val = Some(d)
            if !carry.val.is_empty() {
              let rem = carry.val
              carry.val = ""
              return Emit([rem])
            }
            return Done(d)
          }
          Halt(c) => return Halt(c)
        }
      }
    }
  })
}

///|
/// Encode each `String` element in `self` to UTF-8 `Bytes`.
pub fn[InElem, OutErr, InErr, OutDone, InDone] Channel::encode_text(
  self : Channel[String, InElem, OutErr, InErr, OutDone, InDone],
) -> Channel[Bytes, InElem, OutErr, InErr, OutDone, InDone] {
  self.map_out(s => @utf8.encode(s))
}

///|
/// Decode a `Channel` of `Bytes` chunks into UTF-8 `String` chunks, buffering
/// incomplete trailing multi-byte sequences across chunk boundaries.
pub fn[InElem, OutErr, InErr, OutDone, InDone] Channel::decode_text(
  self : Channel[Bytes, InElem, OutErr, InErr, OutDone, InDone],
  on_invalid~ : (String) -> OutErr,
) -> Channel[String, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    let carry : Array[Byte] = []
    let done_val : Ref[OutDone?] = { val: None, }
    async fn() -> ChannelStep[String, OutErr, OutDone] noraise {
      match done_val.val {
        Some(d) => return Done(d)
        None => ()
      }
      for ;; {
        match up() {
          Emit(chunk) => {
            let out : Array[String] = []
            for bs in chunk {
              let all = concat_bytes(carry, bs)
              carry.clear()
              let n = all.length()
              if n == 0 {
                continue
              }
              let mut lead_idx = n - 1
              let min_scan = if n - 4 > 0 { n - 4 } else { 0 }
              while lead_idx > min_scan && utf8_is_continuation(all[lead_idx]) {
                lead_idx = lead_idx - 1
              }
              let mut split_at = n
              if !utf8_is_continuation(all[lead_idx]) {
                let expected = utf8_lead_expected_len(all[lead_idx])
                let avail = n - lead_idx
                if avail < expected {
                  split_at = lead_idx
                }
              }
              if split_at < n {
                for i in split_at..<n {
                  carry.push(all[i])
                }
              }
              if split_at > 0 {
                let prefix = if split_at == n {
                  all
                } else {
                  bytes_slice(all, 0, split_at)
                }
                let decoded = @utf8.decode(prefix) catch {
                  err =>
                    return Halt(
                      @Concurrent.Cause::fail(
                        on_invalid("invalid UTF-8: \{@debug.to_string(err)}"),
                      ),
                    )
                }
                if !decoded.is_empty() {
                  out.push(decoded)
                }
              }
            }
            if !out.is_empty() {
              return Emit(out)
            }
          }
          Done(d) => {
            done_val.val = Some(d)
            if !carry.is_empty() {
              let rem = Bytes::from_array(carry)
              carry.clear()
              let decoded = @utf8.decode(rem) catch {
                err =>
                  return Halt(
                    @Concurrent.Cause::fail(
                      on_invalid(
                        "truncated trailing UTF-8 sequence: \{@debug.to_string(err)}",
                      ),
                    ),
                  )
              }
              if !decoded.is_empty() {
                return Emit([decoded])
              }
            }
            return Done(d)
          }
          Halt(c) => return Halt(c)
        }
      }
    }
  })
}

///|
/// Decouple upstream production and downstream consumption with an asynchronous
/// bounded/unbounded/dropping/sliding element buffer.
pub fn[A, E] Channel::buffer(
  self : Channel[A, Unit, E, Unit, Unit, Unit],
  capacity : Int32,
  strategy~ : @State.QueueStrategy = Bounded,
) -> Channel[A, Unit, E, Unit, Unit, Unit] {
  Channel::from_stream(self.to_stream().buffer(capacity, strategy~))
}

///|
/// Decouple upstream production and downstream consumption with an asynchronous
/// chunk-level buffer.
pub fn[A, E] Channel::buffer_array(
  self : Channel[A, Unit, E, Unit, Unit, Unit],
  capacity : Int32,
  strategy~ : @State.QueueStrategy = Bounded,
) -> Channel[A, Unit, E, Unit, Unit, Unit] {
  Channel::from_stream(self.to_stream().buffer_array(capacity, strategy~))
}

///|
/// Interrupt this closed-input channel as soon as `signal` resolves.
pub fn[A, E, DVal, DErr] Channel::interrupt_when(
  self : Channel[A, Unit, E, Unit, Unit, Unit],
  signal : @Async.Deferred[DVal, DErr],
) -> Channel[A, Unit, E, Unit, Unit, Unit] {
  Channel::from_stream(self.to_stream().interrupt_when(signal))
}

///|
/// Cleanly halt this closed-input channel once `signal` resolves.
pub fn[A, E, DVal, DErr] Channel::halt_when(
  self : Channel[A, Unit, E, Unit, Unit, Unit],
  signal : @Async.Deferred[DVal, DErr],
) -> Channel[A, Unit, E, Unit, Unit, Unit] {
  Channel::from_stream(self.to_stream().halt_when(signal))
}

///|
/// Run async `handler(cause)` whenever `self` halts, then re-propagate `cause`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::on_error(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  handler : async (@Concurrent.Cause[OutErr]) -> Unit,
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.tap_cause(cause => {
    handler(cause)
    @Concurrent.Outcome::Success(())
  })
}

///|
/// Attach an exit-aware async finalizer to this channel's `AsyncScope`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::on_exit(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  finalizer : async (@Concurrent.ExitStatus) -> Result[Unit, String],
  resource~ : String = "Channel::on_exit",
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  self.ensuring(finalizer, resource~)
}

///|
/// Run async `effect` once before the first pull of `self`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::on_start(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  effect : async () -> @Concurrent.Outcome[Unit, OutErr],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let started : Ref[Bool] = { val: false, }
    let up_ref : Ref[
      (async () -> ChannelStep[OutElem, OutErr, OutDone] noraise)?,
    ] = { val: None, }
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      if !started.val {
        started.val = true
        match run_guarded("Channel::on_start", effect) {
          Success(_) => up_ref.val = Some(self.to_pull(scope, group, input))
          other => return Halt(other.to_cause())
        }
      }
      match up_ref.val {
        Some(up) => up()
        None =>
          Halt(
            @Concurrent.Cause::die({
              message: "Channel::on_start pulled after failed start",
              location: "Channel::on_start",
            }),
          )
      }
    }
  })
}

///|
/// Run async `effect(first)` once on the first emitted element of `self`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::on_first(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  effect : async (OutElem) -> @Concurrent.Outcome[Unit, OutErr],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    let seen : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      for ;; {
        match up() {
          Emit(chunk) =>
            if !chunk.is_empty() {
              if !seen.val {
                seen.val = true
                match run_guarded("Channel::on_first", () => effect(chunk[0])) {
                  Success(_) => return Emit(chunk)
                  other => return Halt(other.to_cause())
                }
              }
              return Emit(chunk)
            }
          Done(d) => return Done(d)
          Halt(c) => return Halt(c)
        }
      }
    }
  })
}

///|
/// Run async `effect` once when `self` completes cleanly with `Done`.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::on_end(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  effect : async () -> @Concurrent.Outcome[Unit, OutErr],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  Channel::from_pull((scope, group, input) => {
    let up = self.to_pull(scope, group, input)
    let ran : Ref[Bool] = { val: false, }
    async fn() -> ChannelStep[OutElem, OutErr, OutDone] noraise {
      match up() {
        Emit(chunk) => Emit(chunk)
        Done(d) => {
          if !ran.val {
            ran.val = true
            match run_guarded("Channel::on_end", effect) {
              Success(_) => ()
              other => return Halt(other.to_cause())
            }
          }
          Done(d)
        }
        Halt(c) => Halt(c)
      }
    }
  })
}

///|
/// Wrap the lifetime of `self` in an `@Observe.Tracer` span that ends
/// deterministically when the channel's `AsyncScope` closes.
pub fn[OutElem, InElem, OutErr, InErr, OutDone, InDone] Channel::with_span(
  self : Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone],
  tracer : @Observe.Tracer,
  name : String,
  kind~ : @Observe.SpanKind = Internal,
  attributes~ : ArrayView[(String, String)] = [][:],
) -> Channel[OutElem, InElem, OutErr, InErr, OutDone, InDone] {
  let attrs = attributes.to_owned()
  Channel::from_pull((scope, group, input) => {
    let span = tracer.start_span(name, kind~, attributes=attrs[:])
    ignore(
      scope.add_finalizer_or_run("Channel::with_span", exit_status => {
        span.end(status=exit_status)
        Ok(())
      }),
    )
    self.to_pull(scope, group, input)
  })
}

///|
/// Run a closed-input channel to completion and return the total number of
/// emitted elements.
pub async fn[OutElem, OutErr, OutDone] Channel::run_count(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
) -> @Concurrent.Outcome[Int32, OutErr] noraise {
  self.run_fold(0, (n, _) => n + 1)
}

///|
/// Run a closed-input channel and execute async `f` for every emitted element.
pub async fn[OutElem, OutErr, OutDone] Channel::run_for_each(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  f : async (OutElem) -> @Concurrent.Outcome[Unit, OutErr],
) -> @Concurrent.Outcome[Unit, OutErr] noraise {
  self.run_fold_async((), (_, x) => f(x))
}

///|
/// Run a closed-input channel and execute async predicate `f` on each emitted
/// element, stopping early as soon as `f(x)` succeeds with `false`.
pub async fn[OutElem, OutErr, OutDone] Channel::run_for_each_while(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  f : async (OutElem) -> @Concurrent.Outcome[Bool, OutErr],
) -> @Concurrent.Outcome[Unit, OutErr] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("Channel::run_for_each_while cancelled before start"),
    )
  }
  let scope = @Async.AsyncScope::new()
  let primary_ref : Ref[@Concurrent.Outcome[Unit, OutErr]] = {
    val: @Concurrent.Outcome::Interrupted(
      UserRequested("Channel::run_for_each_while cancelled"),
    ),
  }
  let cleanup_ref : Ref[Array[@Concurrent.CleanupFailure]] = { val: [], }
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let body = @async.handle_cancellation(() => {
        let step_fn = self.to_pull(scope, group, ChannelInput::empty(()))
        let mut keep_going = true
        while keep_going {
          match step_fn() {
            Emit(chunk) =>
              for x in chunk {
                match run_guarded("Channel::run_for_each_while", () => f(x)) {
                  Success(true) => ()
                  Success(false) => {
                    primary_ref.val = @Concurrent.Outcome::Success(())
                    keep_going = false
                    break
                  }
                  other => {
                    primary_ref.val = @Concurrent.Outcome::from_cause(
                      other.to_cause(),
                    )
                    keep_going = false
                    break
                  }
                }
              }
            Done(_) => {
              primary_ref.val = @Concurrent.Outcome::Success(())
              keep_going = false
            }
            Halt(cause) => {
              primary_ref.val = @Concurrent.Outcome::from_cause(cause)
              keep_going = false
            }
          }
        }
      }) catch {
        err => {
          primary_ref.val = @Concurrent.Outcome::Defect({
            message: "Channel::run_for_each_while raised: \{@debug.to_string(err)}",
            location: "Channel::run_for_each_while",
          })
          Some(())
        }
      }
      if body is None {
        primary_ref.val = @Concurrent.Outcome::Interrupted(
          UserRequested("Channel::run_for_each_while cancelled"),
        )
      }
      cleanup_ref.val = scope.close_sequential(
        primary_ref.val.exit_status(),
        5000,
      )
    })
  }) catch {
    _ => None
  }
  if !scope.is_closed() {
    let extra = scope.close_sequential(primary_ref.val.exit_status(), 5000)
    for cf in extra {
      cleanup_ref.val.push(cf)
    }
  }
  primary_ref.val.attach_cleanup_failures(
    cleanup_ref.val[:],
    location="Channel::run_for_each_while",
  )
}

///|
/// Run a closed-input channel and return `Some(first)` for the first emitted
/// element (stopping immediately) or `None` if empty.
pub async fn[OutElem, OutErr, OutDone] Channel::run_head(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
) -> @Concurrent.Outcome[OutElem?, OutErr] noraise {
  let found : Ref[OutElem?] = { val: None, }
  match
    self.run_for_each_while(x => {
      found.val = Some(x)
      @Concurrent.Outcome::Success(false)
    }) {
    Success(_) => @Concurrent.Outcome::Success(found.val)
    other => @Concurrent.Outcome::from_cause(other.to_cause())
  }
}

///|
/// Run a closed-input channel to completion and return `Some(last)` or `None`
/// if empty.
pub async fn[OutElem, OutErr, OutDone] Channel::run_last(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
) -> @Concurrent.Outcome[OutElem?, OutErr] noraise {
  self.run_fold(None, (_, x) => Some(x))
}

///|
/// Run a closed-input channel to completion, folding emitted elements into `initial`.
pub async fn[OutElem, OutErr, OutDone, S] Channel::run_fold(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  initial : S,
  f : (S, OutElem) -> S,
) -> @Concurrent.Outcome[S, OutErr] noraise {
  self.run_fold_async(initial, (acc, x) => {
    @Concurrent.Outcome::Success(f(acc, x))
  })
}

///|
/// Run a closed-input channel to completion, folding emitted elements
/// asynchronously into `initial`.
pub async fn[OutElem, OutErr, OutDone, S] Channel::run_fold_async(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  initial : S,
  f : async (S, OutElem) -> @Concurrent.Outcome[S, OutErr],
) -> @Concurrent.Outcome[S, OutErr] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("Channel::run_fold_async cancelled before start"),
    )
  }
  let scope = @Async.AsyncScope::new()
  let primary_ref : Ref[@Concurrent.Outcome[S, OutErr]] = {
    val: @Concurrent.Outcome::Interrupted(
      UserRequested("Channel::run_fold_async cancelled"),
    ),
  }
  let cleanup_ref : Ref[Array[@Concurrent.CleanupFailure]] = { val: [], }
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let body = @async.handle_cancellation(() => {
        let mut acc = initial
        let step_fn = self.to_pull(scope, group, ChannelInput::empty(()))
        let mut running = true
        while running {
          match step_fn() {
            Emit(chunk) =>
              for x in chunk {
                match run_guarded("Channel::run_fold_async", () => f(acc, x)) {
                  Success(next) => acc = next
                  other => {
                    primary_ref.val = @Concurrent.Outcome::from_cause(
                      other.to_cause(),
                    )
                    running = false
                    break
                  }
                }
              }
            Done(_) => {
              primary_ref.val = @Concurrent.Outcome::Success(acc)
              running = false
            }
            Halt(cause) => {
              primary_ref.val = @Concurrent.Outcome::from_cause(cause)
              running = false
            }
          }
        }
      }) catch {
        err => {
          primary_ref.val = @Concurrent.Outcome::Defect({
            message: "Channel::run_fold_async raised: \{@debug.to_string(err)}",
            location: "Channel::run_fold_async",
          })
          Some(())
        }
      }
      if body is None {
        primary_ref.val = @Concurrent.Outcome::Interrupted(
          UserRequested("Channel::run_fold_async cancelled"),
        )
      }
      cleanup_ref.val = scope.close_sequential(
        primary_ref.val.exit_status(),
        5000,
      )
    })
  }) catch {
    _ => None
  }
  if !scope.is_closed() {
    let extra = scope.close_sequential(primary_ref.val.exit_status(), 5000)
    for cf in extra {
      cleanup_ref.val.push(cf)
    }
  }
  primary_ref.val.attach_cleanup_failures(
    cleanup_ref.val[:],
    location="Channel::run_fold_async",
  )
}

///|
/// Run a closed-input channel and offer every emitted element into `enqueue`.
/// When `end_on_complete` is `true` (default), ends or fails `enqueue` when the
/// channel terminates.
#alias(run_into_queue)
pub async fn[OutElem, OutErr, OutDone] Channel::to_queue(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  enqueue : @State.Enqueue[OutElem, OutErr],
  end_on_complete~ : Bool = true,
) -> @Concurrent.Outcome[Unit, OutErr] noraise {
  let out = self.run_for_each_while(x => {
    if enqueue.offer(x) {
      @Concurrent.Outcome::Success(true)
    } else if @async.is_being_cancelled() {
      @Concurrent.Outcome::Interrupted(
        UserRequested("Channel::to_queue offer cancelled"),
      )
    } else if enqueue.is_open() {
      // Rejected by a still-open `Dropping` queue: drop and keep going.
      @Concurrent.Outcome::Success(true)
    } else {
      @Concurrent.Outcome::Success(false)
    }
  })
  if end_on_complete {
    match out {
      Success(_) => ignore(enqueue.end())
      other => ignore(enqueue.fail_cause(other.to_cause()))
    }
  }
  out
}

///|
/// Run a closed-input channel and offer each emitted chunk (`Array[OutElem]`)
/// into `enqueue`.
#alias(run_into_queue_array)
pub async fn[OutElem, OutErr, OutDone] Channel::to_queue_array(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  enqueue : @State.Enqueue[Array[OutElem], OutErr],
  end_on_complete~ : Bool = true,
) -> @Concurrent.Outcome[Unit, OutErr] noraise {
  let scope = @Async.AsyncScope::new()
  let primary_ref : Ref[@Concurrent.Outcome[Unit, OutErr]] = {
    val: @Concurrent.Outcome::Interrupted(
      UserRequested("Channel::to_queue_array cancelled"),
    ),
  }
  let cleanup_ref : Ref[Array[@Concurrent.CleanupFailure]] = { val: [], }
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let body = @async.handle_cancellation(() => {
        let step_fn = self.to_pull(scope, group, ChannelInput::empty(()))
        for ;; {
          match step_fn() {
            Emit(chunk) =>
              if !chunk.is_empty() {
                if !enqueue.offer(chunk) &&
                  (@async.is_being_cancelled() || !enqueue.is_open()) {
                  if @async.is_being_cancelled() {
                    primary_ref.val = @Concurrent.Outcome::Interrupted(
                      UserRequested("Channel::to_queue_array offer cancelled"),
                    )
                  } else {
                    primary_ref.val = @Concurrent.Outcome::Success(())
                  }
                  break
                }
              }
            Done(_) => {
              primary_ref.val = @Concurrent.Outcome::Success(())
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
            message: "Channel::to_queue_array raised: \{@debug.to_string(err)}",
            location: "Channel::to_queue_array",
          })
          Some(())
        }
      }
      if body is None {
        primary_ref.val = @Concurrent.Outcome::Interrupted(
          UserRequested("Channel::to_queue_array cancelled"),
        )
      }
      cleanup_ref.val = scope.close_sequential(
        primary_ref.val.exit_status(),
        5000,
      )
    })
  }) catch {
    _ => None
  }
  if !scope.is_closed() {
    let extra = scope.close_sequential(primary_ref.val.exit_status(), 5000)
    for cf in extra {
      cleanup_ref.val.push(cf)
    }
  }
  let final_out = primary_ref.val.attach_cleanup_failures(
    cleanup_ref.val[:],
    location="Channel::to_queue_array",
  )
  if end_on_complete {
    match final_out {
      Success(_) => ignore(enqueue.end())
      other => ignore(enqueue.fail_cause(other.to_cause()))
    }
  }
  final_out
}

///|
/// Run a closed-input channel and publish every emitted element into `pubsub`.
#alias(run_into_pubsub)
pub async fn[OutElem, OutErr, OutDone] Channel::to_pubsub(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  pubsub : @State.BackpressurePubSub[OutElem],
) -> @Concurrent.Outcome[Unit, OutErr] noraise {
  self.run_for_each_while(x => {
    if pubsub.publish(x) {
      @Concurrent.Outcome::Success(true)
    } else if @async.is_being_cancelled() {
      @Concurrent.Outcome::Interrupted(
        UserRequested("Channel::to_pubsub publish cancelled"),
      )
    } else if pubsub.is_open() {
      // Rejected by a still-open `Dropping` hub: drop and keep going.
      @Concurrent.Outcome::Success(true)
    } else {
      @Concurrent.Outcome::Success(false)
    }
  })
}

///|
/// Run a closed-input channel and publish each emitted chunk (`Array[OutElem]`)
/// into `pubsub`.
#alias(run_into_pubsub_array)
pub async fn[OutElem, OutErr, OutDone] Channel::to_pubsub_array(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  pubsub : @State.BackpressurePubSub[Array[OutElem]],
) -> @Concurrent.Outcome[Unit, OutErr] noraise {
  let scope = @Async.AsyncScope::new()
  let primary_ref : Ref[@Concurrent.Outcome[Unit, OutErr]] = {
    val: @Concurrent.Outcome::Interrupted(
      UserRequested("Channel::to_pubsub_array cancelled"),
    ),
  }
  let cleanup_ref : Ref[Array[@Concurrent.CleanupFailure]] = { val: [], }
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let body = @async.handle_cancellation(() => {
        let step_fn = self.to_pull(scope, group, ChannelInput::empty(()))
        for ;; {
          match step_fn() {
            Emit(chunk) =>
              if !chunk.is_empty() {
                if !pubsub.publish(chunk) &&
                  (@async.is_being_cancelled() || !pubsub.is_open()) {
                  if @async.is_being_cancelled() {
                    primary_ref.val = @Concurrent.Outcome::Interrupted(
                      UserRequested(
                        "Channel::to_pubsub_array publish cancelled",
                      ),
                    )
                  } else {
                    primary_ref.val = @Concurrent.Outcome::Success(())
                  }
                  break
                }
              }
            Done(_) => {
              primary_ref.val = @Concurrent.Outcome::Success(())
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
            message: "Channel::to_pubsub_array raised: \{@debug.to_string(err)}",
            location: "Channel::to_pubsub_array",
          })
          Some(())
        }
      }
      if body is None {
        primary_ref.val = @Concurrent.Outcome::Interrupted(
          UserRequested("Channel::to_pubsub_array cancelled"),
        )
      }
      cleanup_ref.val = scope.close_sequential(
        primary_ref.val.exit_status(),
        5000,
      )
    })
  }) catch {
    _ => None
  }
  if !scope.is_closed() {
    let extra = scope.close_sequential(primary_ref.val.exit_status(), 5000)
    for cf in extra {
      cleanup_ref.val.push(cf)
    }
  }
  primary_ref.val.attach_cleanup_failures(
    cleanup_ref.val[:],
    location="Channel::to_pubsub_array",
  )
}

///|
/// Run a closed-input channel and publish every emitted element into `pubsub`.
/// When `shutdown_on_end` is `true`, shuts down `pubsub` when the channel completes
/// or halts (Effect `Channel.runIntoPubSub` parity).
pub async fn[OutElem, OutErr, OutDone] Channel::run_into_pub_sub(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  pubsub : @State.BackpressurePubSub[OutElem],
  shutdown_on_end~ : Bool = false,
) -> @Concurrent.Outcome[Unit, OutErr] noraise {
  let out = self.to_pubsub(pubsub)
  if shutdown_on_end {
    ignore(pubsub.shutdown())
  }
  out
}

///|
/// Run a closed-input channel and publish each emitted chunk (`Array[OutElem]`)
/// into `pubsub`. When `shutdown_on_end` is `true`, shuts down `pubsub` when the
/// channel completes or halts (Effect `Channel.runIntoPubSubArray` parity).
pub async fn[OutElem, OutErr, OutDone] Channel::run_into_pub_sub_array(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  pubsub : @State.BackpressurePubSub[Array[OutElem]],
  shutdown_on_end~ : Bool = false,
) -> @Concurrent.Outcome[Unit, OutErr] noraise {
  let out = self.to_pubsub_array(pubsub)
  if shutdown_on_end {
    ignore(pubsub.shutdown())
  }
  out
}

///|
/// Allocate a bounded `@State.BackpressurePubSub[OutElem]` bound to `scope`, fork
/// a background fiber in `group` pumping all emitted elements of this closed-input
/// channel into it, and return the pubsub handle (Effect `Channel.toPubSub` parity).
pub async fn[OutElem, OutErr, OutDone] Channel::to_pub_sub_scoped(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
  capacity~ : Int32,
  shutdown_on_end~ : Bool = false,
) -> @Concurrent.Outcome[@State.BackpressurePubSub[OutElem], OutErr] noraise {
  scope
  .acquire_release(
    "Channel::to_pub_sub_scoped",
    () => {
      let pubsub : @State.BackpressurePubSub[OutElem] = @State.BackpressurePubSub::bounded(
        capacity,
      )
      let fiber = @Async.Fiber::fork(group, () => {
        @Concurrent.Exit::from_outcome(
          self.run_into_pub_sub(pubsub, shutdown_on_end~),
        )
      })
      @Concurrent.Outcome::Success((pubsub, fiber))
    },
    (pair, _status) => {
      let (pubsub, fiber) = pair
      ignore(pubsub.shutdown())
      ignore(fiber.interrupt())
      Ok(())
    },
  )
  .map(pair => pair.0)
}

///|
/// Allocate a bounded `@State.BackpressurePubSub[Array[OutElem]]` bound to `scope`,
/// fork a background fiber in `group` pumping all emitted chunks of this closed-input
/// channel into it, and return the pubsub handle (Effect `Channel.toPubSubArray` parity).
pub async fn[OutElem, OutErr, OutDone] Channel::to_pub_sub_array_scoped(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  scope : @Async.AsyncScope,
  group : @async.TaskGroup,
  capacity~ : Int32,
  shutdown_on_end~ : Bool = false,
) -> @Concurrent.Outcome[@State.BackpressurePubSub[Array[OutElem]], OutErr] noraise {
  scope
  .acquire_release(
    "Channel::to_pub_sub_array_scoped",
    () => {
      let pubsub : @State.BackpressurePubSub[Array[OutElem]] = @State.BackpressurePubSub::bounded(
        capacity,
      )
      let fiber = @Async.Fiber::fork(group, () => {
        @Concurrent.Exit::from_outcome(
          self.run_into_pub_sub_array(pubsub, shutdown_on_end~),
        )
      })
      @Concurrent.Outcome::Success((pubsub, fiber))
    },
    (pair, _status) => {
      let (pubsub, fiber) = pair
      ignore(pubsub.shutdown())
      ignore(fiber.interrupt())
      Ok(())
    },
  )
  .map(pair => pair.0)
}

///|
/// Run a closed-input channel and publish each emitted chunk as `Take::Chunk`,
/// followed by `Take::End` on completion or `Take::Halt` on failure.
pub async fn[OutElem, OutErr, OutDone] Channel::to_pubsub_take(
  self : Channel[OutElem, Unit, OutErr, Unit, OutDone, Unit],
  pubsub : @State.BackpressurePubSub[Take[OutElem, OutErr]],
) -> @Concurrent.Outcome[Unit, OutErr] noraise {
  let scope = @Async.AsyncScope::new()
  let primary_ref : Ref[@Concurrent.Outcome[Unit, OutErr]] = {
    val: @Concurrent.Outcome::Interrupted(
      UserRequested("Channel::to_pubsub_take cancelled"),
    ),
  }
  let cleanup_ref : Ref[Array[@Concurrent.CleanupFailure]] = { val: [], }
  let _ = @async.handle_cancellation(() => {
    @async.with_task_group(group => {
      let body = @async.handle_cancellation(() => {
        let step_fn = self.to_pull(scope, group, ChannelInput::empty(()))
        for ;; {
          match step_fn() {
            Emit(chunk) =>
              if !chunk.is_empty() {
                if !pubsub.publish(Take::Chunk(chunk)) &&
                  (@async.is_being_cancelled() || !pubsub.is_open()) {
                  if @async.is_being_cancelled() {
                    primary_ref.val = @Concurrent.Outcome::Interrupted(
                      UserRequested("Channel::to_pubsub_take publish cancelled"),
                    )
                  } else {
                    primary_ref.val = @Concurrent.Outcome::Success(())
                  }
                  break
                }
              }
            Done(_) => {
              ignore(pubsub.publish(Take::End))
              primary_ref.val = @Concurrent.Outcome::Success(())
              break
            }
            Halt(cause) => {
              ignore(pubsub.publish(Take::Halt(cause)))
              primary_ref.val = @Concurrent.Outcome::from_cause(cause)
              break
            }
          }
        }
      }) catch {
        err => {
          let cause : @Concurrent.Cause[OutErr] = @Concurrent.Cause::die({
            message: "Channel::to_pubsub_take raised: \{@debug.to_string(err)}",
            location: "Channel::to_pubsub_take",
          })
          ignore(pubsub.publish(Take::Halt(cause)))
          primary_ref.val = @Concurrent.Outcome::from_cause(cause)
          Some(())
        }
      }
      if body is None {
        let cause : @Concurrent.Cause[OutErr] = @Concurrent.Cause::interrupt(
          UserRequested("Channel::to_pubsub_take cancelled"),
        )
        ignore(pubsub.publish(Take::Halt(cause)))
        primary_ref.val = @Concurrent.Outcome::from_cause(cause)
      }
      cleanup_ref.val = scope.close_sequential(
        primary_ref.val.exit_status(),
        5000,
      )
    })
  }) catch {
    _ => None
  }
  if !scope.is_closed() {
    let extra = scope.close_sequential(primary_ref.val.exit_status(), 5000)
    for cf in extra {
      cleanup_ref.val.push(cf)
    }
  }
  primary_ref.val.attach_cleanup_failures(
    cleanup_ref.val[:],
    location="Channel::to_pubsub_take",
  )
}
