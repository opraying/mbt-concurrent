/// - **Overlay**: higher-order — Synchronous and async property-based test runners (`check`, `check_result`, `check_async`) with automatic counterexample shrinking.

///|
/// Result of running a property-based test suite.
#derive(Eq, @debug.Debug)
pub(all) enum CheckReport[A] {
  Passed(Int32)
  Falsified(
    seed~ : UInt64,
    run_index~ : Int32,
    original~ : A,
    shrunk~ : A,
    shrink_steps~ : Int32,
    reason~ : String,
  )
}

///|
pub impl[A : @debug.Debug] Show for CheckReport[A] with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend CheckReport with Show::{output}

///|
/// Return `true` if all property runs passed.
pub fn[A] CheckReport::is_passed(self : CheckReport[A]) -> Bool {
  self is Passed(_)
}

///|
/// Return the minimal shrunk counterexample if the property was falsified.
pub fn[A] CheckReport::shrunk_counterexample(self : CheckReport[A]) -> A? {
  match self {
    Passed(_) => None
    Falsified(shrunk~, ..) => Some(shrunk)
  }
}

///|
/// Format a falsified `CheckReport` as a human-readable diagnostic summary,
/// returning `None` when the property passed.
pub fn[A : Show] CheckReport::format_failure(self : CheckReport[A]) -> String? {
  match self {
    Passed(_) => None
    Falsified(seed~, run_index~, original~, shrunk~, shrink_steps~, reason~) =>
      Some(
        "Property falsified on run #\{run_index} (seed=\{seed}, shrinks=\{shrink_steps}): \{reason}\n  shrunk: \{shrunk}\n  original: \{original}",
      )
  }
}

///|
fn[A] shrink_sync(
  tree : ShrinkTree[A],
  prop : (A) -> Result[Unit, String],
  max_shrinks : Int32,
) -> (A, Int32, String) {
  let mut current = tree
  let mut steps = 0
  let mut last_reason = match prop(tree.value()) {
    Ok(_) => ""
    Err(r) => r
  }
  while steps < max_shrinks {
    let mut improved = false
    for child in current.shrinks() {
      match prop(child.value()) {
        Err(reason) => {
          current = child
          last_reason = reason
          steps = steps + 1
          improved = true
          break
        }
        Ok(_) => ()
      }
    }
    if !improved {
      break
    }
  }
  (current.value(), steps, last_reason)
}

///|
/// Run a synchronous boolean property across `runs` generated inputs, shrinking any failure.
/// Omitted `runs`, `seed`, or `max_shrinks` consult `Gen::configure_global` before falling back
/// to defaults (`100`, `1UL`, `64`).
pub fn[A] check(
  gen : Gen[A],
  prop : (A) -> Bool,
  runs? : Int32,
  seed? : UInt64,
  max_shrinks? : Int32,
) -> CheckReport[A] {
  check_result(
    gen,
    a => if prop(a) { Ok(()) } else { Err("property returned false") },
    runs?,
    seed?,
    max_shrinks?,
  )
}

///|
/// Run a synchronous `Result[Unit, String]` property across `runs` generated inputs, shrinking any failure.
/// Omitted `runs`, `seed`, or `max_shrinks` consult `Gen::configure_global` before falling back
/// to defaults (`100`, `1UL`, `64`).
pub fn[A] check_result(
  gen : Gen[A],
  prop : (A) -> Result[Unit, String],
  runs? : Int32,
  seed? : UInt64,
  max_shrinks? : Int32,
) -> CheckReport[A] {
  let eff_runs = runs.unwrap_or(gen_global_config.runs.unwrap_or(100))
  let eff_seed = seed.unwrap_or(gen_global_config.seed.unwrap_or(1UL))
  let eff_max_shrinks = max_shrinks.unwrap_or(
    gen_global_config.max_shrinks.unwrap_or(64),
  )
  let n = if eff_runs <= 0 { 1 } else { eff_runs }
  let rng = @Concurrent.SimRng::make(eff_seed)
  for i in 0..<n {
    let size = i % 40 + 1
    let tree = gen.generate(rng, size~)
    if prop(tree.value()) is Err(_) {
      let (shrunk, shrink_steps, reason) = shrink_sync(
        tree, prop, eff_max_shrinks,
      )
      return Falsified(
        seed=eff_seed,
        run_index=i,
        original=tree.value(),
        shrunk~,
        shrink_steps~,
        reason~,
      )
    }
  }
  Passed(n)
}

///|
/// Non-falsification abort raised by `check_async` when an async property exits with a
/// `Defect` or `Interrupted` outcome rather than a normal failure.
#derive(Eq, @debug.Debug)
pub(all) suberror CheckAbort {
  Defect(@Concurrent.Defect)
  Interrupted(@Concurrent.CancelReason)
  InterruptedWithCleanup(
    @Concurrent.CancelReason,
    Array[@Concurrent.CleanupFailure],
  )
}

///|
pub impl Show for CheckAbort with fn output(self, logger) {
  logger.write_string(@debug.to_string(self))
}

///|
pub extend CheckAbort with Show::{output}

///|
async fn[A, E : Show] eval_async_prop(
  a : A,
  case_seed : UInt64,
  prop : async (A, TestHarness) -> @Concurrent.Outcome[Bool, E],
) -> Result[Unit, String] {
  let h = TestHarness::make(seed=case_seed)
  let outcome = prop(a, h)
  match outcome {
    @Concurrent.Outcome::Success(true) => Ok(())
    @Concurrent.Outcome::Success(false) => Err("async property returned false")
    @Concurrent.Outcome::Failure(e) => Err("failure: \{e}")
    @Concurrent.Outcome::FailureWithCleanup(e, _) =>
      Err("failure with cleanup: \{e}")
    @Concurrent.Outcome::Interrupted(r) => raise CheckAbort::Interrupted(r)
    @Concurrent.Outcome::InterruptedWithCleanup(r, fs) =>
      raise CheckAbort::InterruptedWithCleanup(r, fs)
    @Concurrent.Outcome::Defect(d) => raise CheckAbort::Defect(d)
  }
}

///|
/// Run an async property against fresh deterministic `TestHarness` instances, shrinking normal
/// failures automatically while propagating `Defect`, `Interrupted`, and task cancellation
/// immediately without shrinking.
/// Omitted `runs`, `seed`, or `max_shrinks` consult `Gen::configure_global` before falling back
/// to defaults (`50`, `1UL`, `32`).
pub async fn[A, E : Show] check_async(
  gen : Gen[A],
  prop : async (A, TestHarness) -> @Concurrent.Outcome[Bool, E],
  runs? : Int32,
  seed? : UInt64,
  max_shrinks? : Int32,
) -> CheckReport[A] {
  let eff_runs = runs.unwrap_or(gen_global_config.runs.unwrap_or(50))
  let eff_seed = seed.unwrap_or(gen_global_config.seed.unwrap_or(1UL))
  let eff_max_shrinks = max_shrinks.unwrap_or(
    gen_global_config.max_shrinks.unwrap_or(32),
  )
  let n = if eff_runs <= 0 { 1 } else { eff_runs }
  let rng = @Concurrent.SimRng::make(eff_seed)
  for i in 0..<n {
    let size = i % 30 + 1
    let case_seed = rng.next_u64()
    let tree = gen.generate(rng, size~)
    if eval_async_prop(tree.value(), case_seed, prop) is Err(first_reason) {
      let mut current = tree
      let mut steps = 0
      let mut last_reason = first_reason
      while steps < eff_max_shrinks {
        let mut improved = false
        for child in current.shrinks() {
          if eval_async_prop(child.value(), case_seed, prop) is Err(reason) {
            current = child
            last_reason = reason
            steps = steps + 1
            improved = true
            break
          }
        }
        if !improved {
          break
        }
      }
      return Falsified(
        seed=eff_seed,
        run_index=i,
        original=tree.value(),
        shrunk=current.value(),
        shrink_steps=steps,
        reason=last_reason,
      )
    }
  }
  Passed(n)
}
