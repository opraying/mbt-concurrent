///|
async test "check_async propagates Outcome::Defect immediately without shrinking" {
  let calls : Ref[Int32] = { val: 0, }
  let defect : @Concurrent.Defect = {
    message: "unexpected invariant violation",
    location: "test:defect",
  }
  let caught : Ref[@Testing.CheckAbort?] = { val: None, }
  try {
    let _ : @Testing.CheckReport[Int32] = @Testing.check_async(
      @Testing.Gen::int_between(10, 100),
      (_n, _h) => {
        calls.val += 1
        let out : @Concurrent.Outcome[Bool, String] = @Concurrent.Outcome::Defect(
          defect,
        )
        out
      },
      runs=20,
      seed=1UL,
    )
  } catch {
    @Testing.CheckAbort::Defect(d) =>
      caught.val = Some(@Testing.CheckAbort::Defect(d))
    _ => abort("expected CheckAbort::Defect")
  }
  assert_eq(calls.val, 1)
  assert_eq(caught.val, Some(@Testing.CheckAbort::Defect(defect)))
}

///|
async test "check_async propagates Outcome::Interrupted and InterruptedWithCleanup immediately without shrinking" {
  let calls1 : Ref[Int32] = { val: 0, }
  let reason = @Concurrent.CancelReason::UserRequested("stop-now")
  let caught1 : Ref[@Testing.CheckAbort?] = { val: None, }
  try {
    let _ : @Testing.CheckReport[Int32] = @Testing.check_async(
      @Testing.Gen::int_between(10, 100),
      (_n, _h) => {
        calls1.val += 1
        let out : @Concurrent.Outcome[Bool, String] = @Concurrent.Outcome::Interrupted(
          reason,
        )
        out
      },
      runs=20,
      seed=2UL,
    )
  } catch {
    @Testing.CheckAbort::Interrupted(r) =>
      caught1.val = Some(@Testing.CheckAbort::Interrupted(r))
    _ => abort("expected CheckAbort::Interrupted")
  }
  assert_eq(calls1.val, 1)
  assert_eq(caught1.val, Some(@Testing.CheckAbort::Interrupted(reason)))

  let calls2 : Ref[Int32] = { val: 0, }
  let cleanup : Array[@Concurrent.CleanupFailure] = [
    { resource: "conn", message: "close failed", timed_out: false, },
  ]
  let caught2 : Ref[@Testing.CheckAbort?] = { val: None, }
  try {
    let _ : @Testing.CheckReport[Int32] = @Testing.check_async(
      @Testing.Gen::int_between(10, 100),
      (_n, _h) => {
        calls2.val += 1
        let out : @Concurrent.Outcome[Bool, String] = @Concurrent.Outcome::InterruptedWithCleanup(
          reason, cleanup,
        )
        out
      },
      runs=20,
      seed=3UL,
    )
  } catch {
    @Testing.CheckAbort::InterruptedWithCleanup(r, fs) =>
      caught2.val = Some(@Testing.CheckAbort::InterruptedWithCleanup(r, fs))
    _ => abort("expected CheckAbort::InterruptedWithCleanup")
  }
  assert_eq(calls2.val, 1)
  assert_eq(
    caught2.val,
    Some(@Testing.CheckAbort::InterruptedWithCleanup(reason, cleanup)),
  )
}

///|
async test "check_async propagates structured task cancellation immediately without shrinking" {
  let calls : Ref[Int32] = { val: 0, }
  let cancelled : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      let res = @async.handle_cancellation(() => {
        let _ : @Testing.CheckReport[Int32] = @Testing.check_async(
          @Testing.Gen::int_between(10, 100),
          (_n, _h) => {
            calls.val += 1
            // Yield in a loop until cancelled by parent task.cancel(); raises @async.Cancelled.
            for _ in 0..<10_000 {
              @async.pause()
            }
            let out : @Concurrent.Outcome[Bool, String] = @Concurrent.Outcome::Success(
              true,
            )
            out
          },
          runs=20,
          seed=1UL,
        )
        ()
      })
      if res is None {
        cancelled.val = true
      }
    })
    @async.pause()
    @async.pause()
    task.cancel()
    ignore(task.wait())
  })
  assert_true(cancelled.val)
  assert_eq(calls.val, 1)
}

///|
async test "check_async propagates Defect encountered during shrinking immediately" {
  let defect : @Concurrent.Defect = {
    message: "boom during shrink",
    location: "test:shrink-defect",
  }
  let caught : Ref[@Testing.CheckAbort?] = { val: None, }
  let entered_shrink : Ref[Bool] = { val: false, }
  let shrink_evals : Ref[Int32] = { val: 0, }
  try {
    let _ : @Testing.CheckReport[Int32] = @Testing.check_async(
      @Testing.Gen::int_between(0, 100),
      (n, _h) => {
        if n >= 50 {
          // Fails normally and enters shrinking toward 0
          entered_shrink.val = true
          let out : @Concurrent.Outcome[Bool, String] = @Concurrent.Outcome::Success(
            false,
          )
          out
        } else if entered_shrink.val && n == 0 {
          // First shrink target (0) triggers a Defect
          shrink_evals.val += 1
          let out : @Concurrent.Outcome[Bool, String] = @Concurrent.Outcome::Defect(
            defect,
          )
          out
        } else {
          let out : @Concurrent.Outcome[Bool, String] = @Concurrent.Outcome::Success(
            true,
          )
          out
        }
      },
      runs=50,
      seed=5UL,
    )
  } catch {
    @Testing.CheckAbort::Defect(d) =>
      caught.val = Some(@Testing.CheckAbort::Defect(d))
    _ => abort("expected CheckAbort::Defect during shrink")
  }
  assert_true(entered_shrink.val)
  assert_eq(caught.val, Some(@Testing.CheckAbort::Defect(defect)))
  assert_eq(shrink_evals.val, 1)
}

///|
async test "check_async still shrinks normal Outcome::Failure counterexamples" {
  let rep : @Testing.CheckReport[Int32] = @Testing.check_async(
    @Testing.Gen::int_between(0, 100),
    (n, _h) => {
      if n < 12 {
        @Concurrent.Outcome::Success(true)
      } else {
        @Concurrent.Outcome::Failure("too big: \{n}")
      }
    },
    runs=80,
    seed=11UL,
  )
  assert_false(rep.is_passed())
  assert_eq(rep.shrunk_counterexample(), Some(12))
}

///|
test "Gen::cause generates Empty, Fail, Die, Interrupt, and combined multi-reason causes" {
  let gen = @Testing.Gen::cause(@Testing.Gen::int_between(1, 50))
  let samples = gen.sample(seed=42UL, count=120)
  let mut has_empty = false
  let mut has_fail = false
  let mut has_die = false
  let mut has_interrupt = false
  let mut has_combined = false
  for c in samples {
    if c.is_empty() {
      has_empty = true
    }
    if c.has_fails() {
      has_fail = true
    }
    if c.has_dies() {
      has_die = true
    }
    if c.has_interrupt() {
      has_interrupt = true
    }
    if c.size() >= 2 {
      has_combined = true
    }
  }
  assert_true(has_empty)
  assert_true(has_fail)
  assert_true(has_die)
  assert_true(has_interrupt)
  assert_true(has_combined)
}

///|
test "Gen::cause shrinks combined causes down to minimal single Fail counterexample" {
  let gen = @Testing.Gen::cause(@Testing.Gen::int_between(0, 100))
  // Property: no failure >= 20
  let rep = @Testing.check(
    gen,
    c => {
      for err in c.all_failures() {
        if err >= 20 {
          return false
        }
      }
      true
    },
    runs=120,
    seed=7UL,
  )
  assert_false(rep.is_passed())
  assert_eq(rep.shrunk_counterexample(), Some(@Concurrent.Cause::fail(20)))
}

///|
test "Gen::cause shrinks Die and Interrupt causes with custom payload generators" {
  let defect_gen = @Testing.Gen::int_between(0, 50).map(code => @Concurrent.Defect::{
    message: "err-\{code}",
    location: "loc",
  })
  let interrupt_gen = @Testing.Gen::int64_between(0L, 100L).map(ms => {
    @Concurrent.CancelReason::TimedOut(ms)
  })
  let gen = @Testing.Gen::cause(
    @Testing.Gen::int_between(0, 10),
    defect_gen~,
    interrupt_gen~,
  )
  // Property: no TimedOut >= 15ms
  let rep = @Testing.check(
    gen,
    c => {
      for r in c.all_interrupts() {
        if r is @Concurrent.CancelReason::TimedOut(ms) && ms >= 15L {
          return false
        }
      }
      true
    },
    runs=150,
    seed=19UL,
  )
  assert_false(rep.is_passed())
  assert_eq(
    rep.shrunk_counterexample(),
    Some(@Concurrent.Cause::interrupt(@Concurrent.CancelReason::TimedOut(15L))),
  )
}

///|
test "Gen::double_unit shrinks via multi-step halving toward zero" {
  let rep = @Testing.check(
    @Testing.Gen::double_unit(),
    d => d < 0.01,
    runs=50,
    seed=3UL,
    max_shrinks=64,
  )
  match rep {
    @Testing.CheckReport::Falsified(original~, shrunk~, shrink_steps~, ..) => {
      assert_true(original >= 0.01)
      assert_true(shrunk >= 0.01 && shrunk < 0.02)
      assert_true(shrink_steps >= 3)
    }
    _ => abort("expected Falsified")
  }
}

///|
test "Gen::double_unit converges tightly toward a mid-range threshold" {
  let rep = @Testing.check(
    @Testing.Gen::double_unit(),
    d => d < 0.25,
    runs=50,
    seed=9UL,
    max_shrinks=64,
  )
  match rep {
    @Testing.CheckReport::Falsified(shrunk~, shrink_steps~, ..) => {
      assert_true(shrunk >= 0.25 && shrunk < 0.26)
      assert_true(shrink_steps >= 2)
    }
    _ => abort("expected Falsified")
  }
}

///|
test "shrink_tree_array removes a middle block when no single deletion fails (Effect Arbitrary.array parity)" {
  // Deterministic 4-element array [8, 27, 0, 1] built through Gen::all -> wait: use array_of with fixed elements!
  let seq_gen : @Testing.Gen[Array[Int32]] = @Testing.Gen::make((_rng, _size) => {
    // Build via Gen::array_of with a deterministic seeded sequence that yields [8, 27, 0, 1]
    let idx : Ref[Int32] = { val: 0, }
    let vals = [8, 27, 0, 1]
    let elem = @Testing.Gen::make((_r, _s) => {
      let i = idx.val
      idx.val = i + 1
      @Testing.ShrinkTree::singleton(vals[i % 4])
    })
    // Find a size/rng call that produces length 4, or test directly via non_empty_array_of
    let mut tree = @Testing.Gen::array_of(elem, max_len=4).generate(
      @Concurrent.SimRng::make(1UL),
      size=4,
    )
    let mut seed = 1UL
    while tree.value().length() != 4 {
      idx.val = 0
      seed = seed + 1UL
      tree = @Testing.Gen::array_of(elem, max_len=4).generate(
        @Concurrent.SimRng::make(seed),
        size=4,
      )
    }
    tree
  })
  // Fails ONLY for [8, 27, 0, 1] and [8, 1]; all single-element deletions pass!
  let rep = @Testing.check(
    seq_gen,
    xs => xs != [8, 27, 0, 1] && xs != [8, 1],
    runs=1,
    seed=1UL,
  )
  assert_eq(rep.shrunk_counterexample(), Some([8, 1]))
}

///|
test "shrink_tree_array removes interior block from 5-element array to [first, last]" {
  let seq_gen : @Testing.Gen[Array[Int32]] = @Testing.Gen::make((_rng, _size) => {
    let idx : Ref[Int32] = { val: 0, }
    let vals = [10, 20, 30, 40, 50]
    let elem = @Testing.Gen::make((_r, _s) => {
      let i = idx.val
      idx.val = i + 1
      @Testing.ShrinkTree::singleton(vals[i % 5])
    })
    let mut seed = 1UL
    let mut tree = @Testing.Gen::array_of(elem, max_len=5).generate(
      @Concurrent.SimRng::make(seed),
      size=5,
    )
    while tree.value().length() != 5 {
      idx.val = 0
      seed = seed + 1UL
      tree = @Testing.Gen::array_of(elem, max_len=5).generate(
        @Concurrent.SimRng::make(seed),
        size=5,
      )
    }
    tree
  })
  // Fails only for [10, 20, 30, 40, 50] and [10, 50]
  let rep = @Testing.check(
    seq_gen,
    xs => xs != [10, 20, 30, 40, 50] && xs != [10, 50],
    runs=1,
    seed=1UL,
  )
  assert_eq(rep.shrunk_counterexample(), Some([10, 50]))
}

///|
test "shrink_tree_array lifts < 16 index cap for element dropping and in-place shrinking" {
  // Property requires length >= 20 AND element at index 19 < 5 (so length cannot shrink,
  // and ONLY shrinking index 19 in place can reduce the counterexample!).
  let long_gen : @Testing.Gen[Array[Int32]] = @Testing.Gen::make((_rng, _size) => {
    let elem = @Testing.Gen::int_between(0, 50)
    let mut seed = 1UL
    let mut tree = @Testing.Gen::array_of(elem, max_len=24).generate(
      @Concurrent.SimRng::make(seed),
      size=24,
    )
    while tree.value().length() < 20 || tree.value()[19] < 20 {
      seed = seed + 1UL
      tree = @Testing.Gen::array_of(elem, max_len=24).generate(
        @Concurrent.SimRng::make(seed),
        size=24,
      )
    }
    tree
  })
  let rep = @Testing.check(
    long_gen,
    xs => xs.length() < 20 || xs[19] < 5,
    runs=1,
    seed=1UL,
    max_shrinks=128,
  )
  match rep.shrunk_counterexample() {
    Some(xs) => {
      assert_eq(xs.length(), 20)
      assert_eq(xs[19], 5)
    }
    None => abort("expected shrunk counterexample")
  }
}

///|
test "shrink_tree_fixed_array (Gen::all) lifts < 16 index cap and shrinks index 19" {
  let gens : Array[@Testing.Gen[Int32]] = []
  for _ in 0..<20 {
    gens.push(@Testing.Gen::int_between(0, 50))
  }
  let fixed = @Testing.Gen::all(gens[:])
  let rep = @Testing.check(
    fixed,
    xs => xs[19] < 7,
    runs=80,
    seed=13UL,
    max_shrinks=128,
  )
  match rep.shrunk_counterexample() {
    Some(xs) => {
      assert_eq(xs.length(), 20)
      assert_eq(xs[19], 7)
    }
    None => abort("expected shrunk fixed array")
  }
}

///|
test "Gen::ascii_string generates full printable ASCII (0x20..=0x7E) and shrinks length and chars" {
  let samples = @Testing.Gen::ascii_string(max_len=24).sample(
    seed=77UL,
    count=80,
  )
  let mut has_upper = false
  let mut has_digit = false
  let mut has_symbol_or_space = false
  for s in samples {
    assert_true(s.length() <= 24)
    for ch in s {
      let code = ch.to_int()
      assert_true(code >= 32 && code <= 126)
      if ch >= 'A' && ch <= 'Z' {
        has_upper = true
      } else if ch >= '0' && ch <= '9' {
        has_digit = true
      } else if !(ch >= 'a' && ch <= 'z') {
        has_symbol_or_space = true
      }
    }
  }
  assert_true(has_upper)
  assert_true(has_digit)
  assert_true(has_symbol_or_space)

  // Shrinking a failing string shrinks to a 1-char string at the minimum failing code point (' ')
  let rep = @Testing.check(
    @Testing.Gen::ascii_string(max_len=20),
    s => s.length() == 0,
    runs=40,
    seed=5UL,
  )
  assert_eq(rep.shrunk_counterexample(), Some(" "))
}

///|
test "Gen::filter strictly preserves predicate across samples and shrunk candidates" {
  let evens = @Testing.Gen::int_between(0, 200).filter(n => n % 2 == 0)
  for v in evens.sample(seed=31UL, count=60) {
    assert_eq(v % 2, 0)
  }
  // Verify every candidate evaluated during shrinking also satisfies `n % 2 == 0`
  let seen_odd : Ref[Bool] = { val: false, }
  let rep = @Testing.check(
    evens,
    n => {
      if n % 2 != 0 {
        seen_odd.val = true
      }
      n < 30
    },
    runs=80,
    seed=31UL,
  )
  assert_false(seen_odd.val)
  assert_eq(rep.shrunk_counterexample(), Some(30))
}

///|
test "panic Gen::filter aborts when max_attempts is exhausted instead of returning invalid value" {
  let impossible = @Testing.Gen::int_between(0, 10).filter(
    n => n > 100,
    max_attempts=8,
  )
  ignore(impossible.sample(seed=1UL, count=1))
}

///|
test "Gen composition parity: flat_map dependent shrinking, deterministic seed replay, and ShrinkTree laws" {
  // Dependent generator: choose n in [1, 20], then generate m in [0, n]; shrink jointly!
  let dep = @Testing.Gen::int_between(1, 20).flat_map(n => {
    @Testing.Gen::int_between(0, n).map(m => (n, m))
  })
  // Invariant: m <= n always holds
  assert_true(
    @Testing.check(dep, p => p.1 <= p.0, runs=80, seed=4UL).is_passed(),
  )

  // Dependent counterexample shrinks inner value to 5 and replays identically for the same seed
  let rep1 = @Testing.check(dep, p => p.1 < 5, runs=100, seed=4UL)
  let rep2 = @Testing.check(dep, p => p.1 < 5, runs=100, seed=4UL)
  assert_eq(rep1, rep2)
  match rep1.shrunk_counterexample() {
    Some((n, m)) => {
      assert_eq(m, 5)
      assert_true(n >= 5 && n <= 20)
    }
    None => abort("expected shrunk counterexample")
  }

  // ShrinkTree::map and ShrinkTree::flat_map preserve root and child structure
  let tree = @Testing.ShrinkTree::make(10, () => {
    [@Testing.ShrinkTree::singleton(0), @Testing.ShrinkTree::singleton(5)]
  })
  let mapped = tree.map(x => x * 2)
  assert_eq(mapped.value(), 20)
  assert_eq(mapped.shrinks().map(c => c.value()), [0, 10])
}
