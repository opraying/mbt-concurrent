/// - **Overlay**: raii-async — `CloseGate`: wakes I/O that is pending on a handle when the handle is closed.

///|
/// Close coordination for an I/O handle whose `close` does not wake a task
/// blocked on it, such as a `moonbitlang/core/async` socket, TLS session or
/// HTTP connection (docs/UPSTREAM_ISSUES.md#u1).
///
/// Every blocking call on the handle runs through `race`, which also ends
/// (with `None`) when `close` is called. The handle itself is released
/// (the `release` callback) only once no call is in flight, so it is never
/// freed under a pending call.
pub struct CloseGate {
  priv mut closed : Bool
  priv signal : Deferred[Unit, Unit]
  priv mut in_flight : Int32
  priv mut released : Bool
  priv release : () -> Unit
}

///|
/// Create an open gate. `release` runs exactly once, after `close`, as soon
/// as no `race` call is in flight.
pub fn CloseGate::new(release~ : () -> Unit = () => ()) -> CloseGate {
  {
    closed: false,
    signal: Deferred::new(),
    in_flight: 0,
    released: false,
    release,
  }
}

///|
/// Whether `close` has been called.
pub fn CloseGate::is_closed(self : CloseGate) -> Bool {
  self.closed
}

///|
/// Number of `race` calls currently running.
pub fn CloseGate::in_flight(self : CloseGate) -> Int32 {
  self.in_flight
}

///|
/// Close the gate: wake every pending `race` (each ends with `None`) and run
/// `release` now if nothing is in flight, otherwise when the last pending
/// call has ended. Idempotent.
pub fn CloseGate::close(self : CloseGate) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  ignore(self.signal.succeed(()))
  self.release_if_idle()
}

///|
fn CloseGate::release_if_idle(self : CloseGate) -> Unit {
  if self.closed && self.in_flight == 0 && !self.released {
    self.released = true
    (self.release)()
  }
}

///|
/// Run `op` until it ends or the gate is closed. `Some(result)` when `op`
/// finished first; `None` when the gate was closed first (`op` is then
/// cancelled) or was already closed (`op` does not start). Errors raised by
/// `op` and cancellation of the caller propagate.
pub async fn[X] CloseGate::race(self : CloseGate, op : async () -> X) -> X? {
  if self.closed {
    return None
  }
  self.in_flight += 1
  defer {
    self.in_flight -= 1
    self.release_if_idle()
  }
  let got : Ref[X?] = { val: None, }
  // set when close won the race; `op` may turn its cancellation into a value
  let woken : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      // `wait` also returns when this watcher is cancelled
      ignore(self.signal.wait())
      if self.closed && !@async.is_being_cancelled() {
        woken.val = true
        group.return_immediately()
      }
    })
    got.val = Some(op())
    group.return_immediately()
  })
  if woken.val {
    None
  } else {
    got.val
  }
}
