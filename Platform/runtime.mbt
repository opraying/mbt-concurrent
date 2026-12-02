/// - **Overlay**: raii-async — Effect-v4 `Runtime` main-program runner with signal-driven cancellation, scope finalization, `Cause` reporting, and customizable teardown/exit-code mapping.

///|
/// OS termination signals that can be wired to global async cancellation on native/wasm.
#derive(Eq, @debug.Debug)
pub(all) enum ProcessSignal {
  SigInt
  SigTerm
  SigHup
  SigBreak
}

///|
/// Reusable main-program runner and Effect-v4 `Runtime` entry-point helpers (`run_main`,
/// `default_teardown`, `make_run_main`, `install_cancellation_signals`).
pub struct Runtime {
  priv on_exit : (Int32) -> Unit
  priv install_signals : Bool
}

///|
/// Configure which OS signals trigger structured cancellation of the running async
/// program on `native` and `wasm` (no-op on `js`).
pub fn Runtime::install_cancellation_signals(
  signals~ : ArrayView[ProcessSignal] = [SigInt, SigTerm],
) -> Unit {
  runtime_install_signals(signals)
}

///|
/// Canonical marker key associated with custom process exit codes on structured
/// error values (Effect `Runtime.errorExitCode`).
pub fn Runtime::error_exit_code() -> String {
  "~effect/Runtime/errorExitCode"
}

///|
/// Canonical marker key controlling automatic `run_main` error logging on structured
/// error values (Effect `Runtime.errorReported`).
pub fn Runtime::error_reported() -> String {
  "~effect/Runtime/errorReported"
}

///|
/// Determine whether `exit`'s failure should be automatically reported by `run_main`
/// (Effect `Runtime.getErrorReported`). Returns `false` for successes and
/// interrupt-only causes; for typed failures, consults `error_reported` when
/// provided and defaults to `true`.
pub fn[A, E] Runtime::get_error_reported(
  exit : @Concurrent.Exit[A, E],
  error_reported? : (E) -> Bool,
) -> Bool {
  match exit {
    ExitSuccess(_) => false
    ExitFailure(cause) =>
      if cause.is_interrupted_only() {
        false
      } else {
        match (error_reported, cause.first_failure()) {
          (Some(f), Some(err)) => f(err)
          _ => true
        }
      }
  }
}

///|
/// Compute the conventional process exit code for `exit` (Effect `Runtime.defaultTeardown`
/// rules): `0` on success, `interrupt_exit_code` (default `130`) for interrupt-only
/// causes, `error_exit_code(err)` when provided for the first typed failure, otherwise `1`.
pub fn[A, E] Runtime::default_exit_code(
  exit : @Concurrent.Exit[A, E],
  error_exit_code? : (E) -> Int32,
  interrupt_exit_code~ : Int32 = 130,
) -> Int32 {
  match exit {
    ExitSuccess(_) => 0
    ExitFailure(cause) =>
      if cause.is_interrupted_only() {
        interrupt_exit_code
      } else {
        match (error_exit_code, cause.first_failure()) {
          (Some(f), Some(err)) => f(err)
          _ => 1
        }
      }
  }
}

///|
/// Default teardown handler translating `exit` into a process exit code and invoking
/// `on_exit` (Effect `Runtime.defaultTeardown`).
pub fn[A, E] Runtime::default_teardown(
  exit : @Concurrent.Exit[A, E],
  on_exit : (Int32) -> Unit,
  error_exit_code? : (E) -> Int32,
  interrupt_exit_code~ : Int32 = 130,
) -> Unit {
  on_exit(
    Runtime::default_exit_code(exit, error_exit_code?, interrupt_exit_code~),
  )
}

///|
/// Report a non-interrupted `Cause` to `env`'s logger and error reporter.
pub fn[E] Runtime::report_cause(
  env : @Async.Env,
  cause : @Concurrent.Cause[E],
  render_error? : (E) -> String,
) -> Unit {
  if cause.is_empty() || cause.is_interrupted_only() {
    return ()
  }
  let render = render_error.unwrap_or(_ => "<error>")
  let pretty = cause.pretty_with(render)
  env.log_error(pretty)
  env.error_reporter().report_cause_with(cause, render)
}

///|
/// Run `program` inside a scoped `@Async.Env`, install cancellation signals when
/// `install_signals` is `true`, ensure scope finalizers run on exit or interruption,
/// report non-interrupt failures unless `disable_error_reporting` is `true`, and return
/// both the resulting `@Concurrent.Exit` and computed exit code without terminating the
/// host process.
pub async fn[A, E] Runtime::run_main_with_code(
  program : async (@Async.Env, @Async.AsyncScope) -> @Concurrent.Exit[A, E],
  env~ : @Async.Env = @Async.Env::live(),
  disable_error_reporting~ : Bool = false,
  install_signals~ : Bool = true,
  cleanup_timeout_ms~ : Int32 = 5000,
  render_error? : (E) -> String,
  error_exit_code? : (E) -> Int32,
  interrupt_exit_code~ : Int32 = 130,
  teardown? : (@Concurrent.Exit[A, E], (Int32) -> Unit) -> Unit,
) -> (@Concurrent.Exit[A, E], Int32) noraise {
  let (exit, code, _) = runtime_run_main_impl(
    program, env, disable_error_reporting, install_signals, cleanup_timeout_ms, render_error,
    error_exit_code, interrupt_exit_code, teardown,
  )
  (exit, code)
}

///|
/// Shared body of `run_main_with_code` and `run_main`; the third component
/// tells whether the program was cancelled (by a cancellation signal under
/// `run_main`), even if it then handled that and returned.
async fn[A, E] runtime_run_main_impl(
  program : async (@Async.Env, @Async.AsyncScope) -> @Concurrent.Exit[A, E],
  env : @Async.Env,
  disable_error_reporting : Bool,
  install_signals : Bool,
  cleanup_timeout_ms : Int32,
  render_error : ((E) -> String)?,
  error_exit_code : ((E) -> Int32)?,
  interrupt_exit_code : Int32,
  teardown : ((@Concurrent.Exit[A, E], (Int32) -> Unit) -> Unit)?,
) -> (@Concurrent.Exit[A, E], Int32, Bool) noraise {
  let cancelled : Ref[Bool] = { val: false, }
  if install_signals {
    runtime_install_signals([ProcessSignal::SigInt, ProcessSignal::SigTerm][:])
  }
  let (outcome, cleanup_cause) = @Async.with_async_scope(
    Sequential,
    cleanup_timeout_ms,
    scope => {
      match
        (@async.handle_cancellation(() => program(env, scope)) catch {
          err =>
            Some(
              @Concurrent.Exit::die({
                message: @debug.to_string(err),
                location: "Runtime.run_main",
              }),
            )
        }) {
        Some(exit) => {
          // the program may have caught the cancellation and returned
          if @async.is_being_cancelled() {
            cancelled.val = true
          }
          exit.to_outcome()
        }
        None => {
          cancelled.val = true
          @Concurrent.Outcome::Interrupted(
            Shutdown("interrupted by cancellation signal"),
          )
        }
      }
    },
  )
  let base_exit = @Concurrent.Exit::from_outcome(outcome)
  let final_exit : @Concurrent.Exit[A, E] = if cleanup_cause.is_empty() {
    base_exit
  } else {
    match base_exit {
      ExitSuccess(_) => ExitFailure(cleanup_cause)
      ExitFailure(cause) => ExitFailure(cause.combine(cleanup_cause))
    }
  }
  if !disable_error_reporting {
    if final_exit is ExitFailure(cause) {
      Runtime::report_cause(env, cause, render_error?)
    }
  }
  let code_ref = Ref(0)
  match teardown {
    Some(td) => td(final_exit, c => code_ref.val = c)
    None =>
      Runtime::default_teardown(
        final_exit,
        c => code_ref.val = c,
        error_exit_code?,
        interrupt_exit_code~,
      )
  }
  (final_exit, code_ref.val, cancelled.val || @async.is_being_cancelled())
}

///|
/// Run `program` as the process entry point (Effect `Runtime.runMain`), invoking
/// `on_exit` with the final exit code. Without `on_exit` it follows Effect's
/// Node runner: the process exits explicitly with `code` when `code != 0` or
/// when a cancellation signal (SIGINT/SIGTERM) was received, so a program that
/// handles the signal itself and succeeds exits 0 rather than dying from the
/// signal (128 + signal); otherwise it returns and the process ends normally.
pub async fn[A, E] Runtime::run_main(
  program : async (@Async.Env, @Async.AsyncScope) -> @Concurrent.Exit[A, E],
  env~ : @Async.Env = @Async.Env::live(),
  disable_error_reporting~ : Bool = false,
  install_signals~ : Bool = true,
  cleanup_timeout_ms~ : Int32 = 5000,
  render_error? : (E) -> String,
  error_exit_code? : (E) -> Int32,
  interrupt_exit_code~ : Int32 = 130,
  teardown? : (@Concurrent.Exit[A, E], (Int32) -> Unit) -> Unit,
  on_exit? : (Int32) -> Unit,
) -> Unit noraise {
  let (_exit, code, signalled) = runtime_run_main_impl(
    program, env, disable_error_reporting, install_signals, cleanup_timeout_ms, render_error,
    error_exit_code, interrupt_exit_code, teardown,
  )
  match on_exit {
    Some(cb) => cb(code)
    None => if code != 0 || signalled { @env.exit(code) }
  }
}

///|
/// Build a reusable `Runtime` runner wired to a custom host `on_exit` callback (Effect
/// `Runtime.makeRunMain`).
pub fn Runtime::make_run_main(
  on_exit : (Int32) -> Unit,
  install_signals~ : Bool = true,
) -> Runtime {
  { on_exit, install_signals, }
}

///|
/// Execute `program` using this `Runtime`'s exit handler and signal policy.
pub async fn[A, E] Runtime::run(
  self : Runtime,
  program : async (@Async.Env, @Async.AsyncScope) -> @Concurrent.Exit[A, E],
  env~ : @Async.Env = @Async.Env::live(),
  disable_error_reporting~ : Bool = false,
  cleanup_timeout_ms~ : Int32 = 5000,
  render_error? : (E) -> String,
  error_exit_code? : (E) -> Int32,
  interrupt_exit_code~ : Int32 = 130,
  teardown? : (@Concurrent.Exit[A, E], (Int32) -> Unit) -> Unit,
) -> Unit noraise {
  Runtime::run_main(
    program,
    env~,
    disable_error_reporting~,
    install_signals=self.install_signals,
    cleanup_timeout_ms~,
    render_error?,
    error_exit_code?,
    interrupt_exit_code~,
    teardown?,
    on_exit=self.on_exit,
  )
}
