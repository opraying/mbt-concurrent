/// - **Overlay**: raii-async — Effect-v4 `Resource[A, E]` auto-refreshing / manually refreshable scoped singleton backed by `@Async.ScopedRef[A, E]`.

///|
fn[A, B, E] recast_resource_non_success(
  out : @Concurrent.Outcome[A, E],
  location : String,
) -> @Concurrent.Outcome[B, E] {
  match out {
    Failure(e) => @Concurrent.Outcome::Failure(e)
    FailureWithCleanup(e, fs) => @Concurrent.Outcome::FailureWithCleanup(e, fs)
    Interrupted(r) => @Concurrent.Outcome::Interrupted(r)
    InterruptedWithCleanup(r, fs) =>
      @Concurrent.Outcome::InterruptedWithCleanup(r, fs)
    Defect(d) => @Concurrent.Outcome::Defect(d)
    Success(_) =>
      @Concurrent.Outcome::Defect({
        message: "internal: expected non-success outcome",
        location,
      })
  }
}

///|
async fn close_resource_scope_protected(
  scope : @Async.AsyncScope,
  exit : @Concurrent.ExitStatus,
  cleanup_timeout_ms : Int32,
) -> Array[@Concurrent.CleanupFailure] noraise {
  @async.protect_from_cancel(() => {
    scope.close_sequential(exit, cleanup_timeout_ms)
  }) catch {
    err =>
      [
        {
          resource: "Resource",
          message: "resource scope close raised: \{@debug.to_string(err)}",
          timed_out: false,
        },
      ]
  }
}

///|
/// Manually or automatically refreshable scoped singleton resource backed by
/// `@Async.ScopedRef[A, E]` (Effect v4 `Resource[A, E]`).
/// Each `refresh()` acquires the next generation inside a fresh child `@Async.AsyncScope`
/// before tearing down the previous generation, leaving the live value intact on failure.
pub struct Resource[A, E] {
  priv resource_scope : @Async.AsyncScope
  priv scoped_ref : @Async.ScopedRef[A, E]
  priv acquire : async (@Async.AsyncScope) -> @Concurrent.Outcome[A, E]
  priv cleanup_timeout_ms : Int32
  priv mut refreshes : Int32
  priv mut closed : Bool
}

///|
/// Create a manually refreshable `Resource[A, E]` bound to `scope`.
/// Acquires the initial value immediately inside a child scope; on failure, cleans up
/// any partial resources and returns the failure outcome.
pub async fn[A, E] Resource::manual(
  scope : @Async.AsyncScope,
  acquire : async (@Async.AsyncScope) -> @Concurrent.Outcome[A, E],
  cleanup_timeout_ms~ : Int32 = 5000,
) -> @Concurrent.Outcome[Resource[A, E], E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("Resource::manual cancelled before start"),
    )
  }
  let resource_scope = match scope.fork() {
    Ok(s) => s
    Err(msg) =>
      return @Concurrent.Outcome::Defect({
        message: msg,
        location: "Resource::manual",
      })
  }
  match
    @Async.ScopedRef::from_acquire(resource_scope, acquire, cleanup_timeout_ms~) {
    Success(scoped_ref) =>
      @Concurrent.Outcome::Success({
        resource_scope,
        scoped_ref,
        acquire,
        cleanup_timeout_ms,
        refreshes: 0,
        closed: false,
      })
    other => {
      let cfs = close_resource_scope_protected(
        resource_scope,
        other.exit_status(),
        cleanup_timeout_ms,
      )
      let recast : @Concurrent.Outcome[Resource[A, E], E] = recast_resource_non_success(
        other, "Resource::manual",
      )
      recast.attach_cleanup_failures(cfs[:], location="Resource::manual")
    }
  }
}

///|
/// Create an automatically refreshing `Resource[A, E]` bound to `scope`.
/// Acquires the initial value immediately, then spawns a background refresh fiber inside
/// `group` driven by `schedule` and `clock` (default `@Async.AsyncClock::live()`).
/// Closing `scope` (or calling `close()`) stops and awaits the background refresh fiber
/// BEFORE tearing down the active resource generation.
#alias(auto)
pub async fn[A, E, Out] Resource::auto_refresh(
  group : @async.TaskGroup,
  scope : @Async.AsyncScope,
  acquire : async (@Async.AsyncScope) -> @Concurrent.Outcome[A, E],
  schedule : @Schedule.StepSchedule[Out, Unit],
  clock~ : @Async.AsyncClock = @Async.AsyncClock::live(),
  cleanup_timeout_ms~ : Int32 = 5000,
) -> @Concurrent.Outcome[Resource[A, E], E] noraise {
  if @async.is_being_cancelled() {
    return @Concurrent.Outcome::Interrupted(
      UserRequested("Resource::auto_refresh cancelled before start"),
    )
  }
  let res = match Resource::manual(scope, acquire, cleanup_timeout_ms~) {
    Success(r) => r
    other => return other
  }
  // Fork bg_scope AFTER ScopedRef so LIFO child-scope teardown closes bg_scope
  // (interrupting & awaiting the refresher fiber) BEFORE ScopedRef tears down the resource!
  let bg_scope = match res.resource_scope.fork() {
    Ok(s) => s
    Err(msg) => {
      ignore(res.close())
      return @Concurrent.Outcome::Defect({
        message: msg,
        location: "Resource::auto_refresh",
      })
    }
  }
  let fiber : @Async.Fiber[Unit, Unit] = @Async.Fiber::fork_daemon(group, () => {
    let driver = schedule.to_driver()
    for ;; {
      if res.closed ||
        res.resource_scope.is_closed() ||
        @async.is_being_cancelled() {
        break
      }
      match driver.step(clock.now_ms(), ()) {
        Continue(_, delay_ms) => {
          if delay_ms > 0L {
            if !clock.sleep_ms(delay_ms) {
              break
            }
          } else {
            let ok = @async.handle_cancellation(() => @async.pause()) catch {
              _ => None
            }
            if ok is None {
              break
            }
          }
          if res.closed ||
            res.resource_scope.is_closed() ||
            @async.is_being_cancelled() {
            break
          }
          ignore(res.refresh())
        }
        Done(_) => break
      }
    }
    @Concurrent.Exit::succeed(())
  })
  match
    bg_scope.add_finalizer("resource-auto-refresh", _exit => {
      res.closed = true
      // Wait for the refresher cancellably: `Fiber::interrupt` waits under
      // `protect_from_cancel`, so a refresh stuck in its (protected) acquire would make
      // close hang past `cleanup_timeout_ms` instead of reporting a timed-out finalizer.
      fiber.interrupt_fork()
      ignore(fiber.join())
      Ok(())
    }) {
    Ok(_) => @Concurrent.Outcome::Success(res)
    Err(msg) => {
      res.closed = true
      fiber.interrupt_fork()
      ignore(res.close())
      @Concurrent.Outcome::Defect({
        message: msg,
        location: "Resource::auto_refresh",
      })
    }
  }
}

///|
/// Synchronously read the currently active resource value.
pub fn[A, E] Resource::get(self : Resource[A, E]) -> A {
  self.scoped_ref.get()
}

///|
/// Acquire a new resource generation inside a fresh child `@Async.AsyncScope`, atomically
/// swap it in, and close the previous generation's scope. Increments `refresh_count()` on
/// success; leaves the current resource untouched on failure.
pub async fn[A, E] Resource::refresh(
  self : Resource[A, E],
) -> @Concurrent.Outcome[A, E] noraise {
  if self.closed || self.resource_scope.is_closed() {
    // Effect parity: refreshing a resource whose scope is closed still runs the
    // acquisition, releases what it acquired right away, and is interrupted.
    let orphan = @Async.AsyncScope::new()
    let _acquired : @Concurrent.Outcome[A, E] = @async.protect_from_cancel(() => {
      (self.acquire)(orphan)
    }) catch {
      err =>
        @Concurrent.Outcome::Defect({
          message: "resource refresh after close raised: \{@debug.to_string(err)}",
          location: "Resource::refresh",
        })
    }
    ignore(
      close_resource_scope_protected(
        orphan,
        @Concurrent.ExitStatus::Succeeded,
        self.cleanup_timeout_ms,
      ),
    )
    return @Concurrent.Outcome::Interrupted(
      UserRequested("cannot refresh Resource: scope already closed"),
    )
  }
  let out = self.scoped_ref.set_async(self.acquire)
  if out is Success(_) {
    self.refreshes = self.refreshes + 1
  }
  out
}

///|
/// Return the number of successful refreshes completed since initial acquisition.
pub fn[A, E] Resource::refresh_count(self : Resource[A, E]) -> Int32 {
  self.refreshes
}

///|
/// Explicitly stop any background auto-refresh loop and close the active resource scope,
/// returning any cleanup failures encountered during teardown.
pub async fn[A, E] Resource::close(
  self : Resource[A, E],
) -> Array[@Concurrent.CleanupFailure] noraise {
  self.closed = true
  close_resource_scope_protected(
    self.resource_scope,
    @Concurrent.ExitStatus::Succeeded,
    self.cleanup_timeout_ms,
  )
}
