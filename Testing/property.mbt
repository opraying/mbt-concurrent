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
pub fn[A] check(
  gen : Gen[A],
  prop : (A) -> Bool,
  runs~ : Int32 = 100,
  seed~ : UInt64 = 1UL,
  max_shrinks~ : Int32 = 64,
) -> CheckReport[A] {
  check_result(
    gen,
    a => if prop(a) { Ok(()) } else { Err("property returned false") },
    runs~,
    seed~,
    max_shrinks~,
  )
}

///|
/// Run a synchronous `Result[Unit, String]` property across `runs` generated inputs, shrinking any failure.
pub fn[A] check_result(
  gen : Gen[A],
  prop : (A) -> Result[Unit, String],
  runs~ : Int32 = 100,
  seed~ : UInt64 = 1UL,
  max_shrinks~ : Int32 = 64,
) -> CheckReport[A] {
  let n = if runs <= 0 { 1 } else { runs }
  let rng = @Concurrent.SimRng::make(seed)
  for i in 0..<n {
    let size = i % 40 + 1
    let tree = gen.generate(rng, size~)
    if prop(tree.value()) is Err(_) {
      let (shrunk, shrink_steps, reason) = shrink_sync(tree, prop, max_shrinks)
      return Falsified(
        seed~,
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
async fn[A, E : Show] eval_async_prop(
  a : A,
  case_seed : UInt64,
  prop : async (A, TestHarness) -> @Concurrent.Outcome[Bool, E],
) -> Result[Unit, String] noraise {
  let h = TestHarness::make(seed=case_seed)
  let outcome : @Concurrent.Outcome[Bool, E]? = @async.handle_cancellation(() => {
    prop(a, h)
  }) catch {
    err => return Err("raised: \{err}")
  }
  match outcome {
    None => Err("cancelled")
    Some(@Concurrent.Outcome::Success(true)) => Ok(())
    Some(@Concurrent.Outcome::Success(false)) =>
      Err("async property returned false")
    Some(@Concurrent.Outcome::Failure(e)) => Err("failure: \{e}")
    Some(@Concurrent.Outcome::FailureWithCleanup(e, _)) =>
      Err("failure with cleanup: \{e}")
    Some(@Concurrent.Outcome::Interrupted(r)) => Err("interrupted: \{r}")
    Some(@Concurrent.Outcome::InterruptedWithCleanup(r, _)) =>
      Err("interrupted with cleanup: \{r}")
    Some(@Concurrent.Outcome::Defect(d)) => Err("defect: \{d}")
  }
}

///|
/// Run an async property against fresh deterministic `TestHarness` instances, shrinking failures automatically.
pub async fn[A, E : Show] check_async(
  gen : Gen[A],
  prop : async (A, TestHarness) -> @Concurrent.Outcome[Bool, E],
  runs~ : Int32 = 50,
  seed~ : UInt64 = 1UL,
  max_shrinks~ : Int32 = 32,
) -> CheckReport[A] noraise {
  let n = if runs <= 0 { 1 } else { runs }
  let rng = @Concurrent.SimRng::make(seed)
  for i in 0..<n {
    let size = i % 30 + 1
    let case_seed = rng.next_u64()
    let tree = gen.generate(rng, size~)
    if eval_async_prop(tree.value(), case_seed, prop) is Err(first_reason) {
      let mut current = tree
      let mut steps = 0
      let mut last_reason = first_reason
      while steps < max_shrinks {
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
        seed~,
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
