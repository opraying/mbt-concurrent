///|
test "Gen and check shrink failing arrays to minimal counterexample" {
  let gen = @Testing.Gen::array_of(
    @Testing.Gen::int_between(0, 100),
    max_len=15,
  )
  // Property: sum <= 50 (false for many random arrays; minimal failing array has length 1 with [51])
  let report = @Testing.check(
    gen,
    xs => {
      let mut sum = 0
      for x in xs {
        sum = sum + x
      }
      sum <= 50
    },
    runs=100,
    seed=42UL,
  )
  assert_false(report.is_passed())
  match report {
    @Testing.CheckReport::Falsified(shrunk~, shrink_steps~, ..) => {
      assert_true(shrink_steps > 0)
      assert_eq(shrunk.length(), 1)
      assert_eq(shrunk[0], 51)
    }
    _ => abort("expected Falsified")
  }
}

///|
test "Gen combinators and passing properties" {
  let pair_gen = @Testing.Gen::int_between(-100, 100).zip(
    @Testing.Gen::int_between(-100, 100),
  )
  let rep = @Testing.check(
    pair_gen,
    p => p.0 + p.1 == p.1 + p.0,
    runs=100,
    seed=7UL,
  )
  assert_true(rep.is_passed())

  let str_samples = @Testing.Gen::ascii_string(max_len=8).sample(
    seed=9UL,
    count=5,
  )
  assert_eq(str_samples.length(), 5)
  let chosen = @Testing.Gen::one_of(["a", "b", "c"][:]).sample(
    seed=3UL,
    count=6,
  )
  for s in chosen {
    assert_true(s == "a" || s == "b" || s == "c")
  }
}

///|
async test "TestHarness::advance_until_idle drives Schedule::retry deterministically" {
  let h = @Testing.TestHarness::make(start_ms=100L, seed=11UL)
  let attempts : Ref[Int32] = { val: 0, }
  let done : Ref[@Concurrent.Outcome[Int32, String]?] = { val: None, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      let sched = @Schedule.StepSchedule::spaced(
        @Concurrent.Duration::millis(25L),
      ).both(@Schedule.StepSchedule::recurs(3))
      let out = @Schedule.retry(
        sched,
        () => {
          attempts.val = attempts.val + 1
          if attempts.val < 3 {
            @Concurrent.Outcome::Failure("retry")
          } else {
            @Concurrent.Outcome::Success(attempts.val)
          }
        },
        clock=h.clock(),
      )
      done.val = Some(out)
    })
    let fired = h.advance_until_idle(@Concurrent.Duration::millis(25L))
    assert_eq(fired, 2)
  })
  assert_eq(done.val, Some(@Concurrent.Outcome::Success(3)))
  assert_eq(h.now_ms(), 150L)
}

///|
async test "check_async verifies concurrent properties with TestHarness" {
  let gen = @Testing.Gen::int_between(1, 5)
  let report : @Testing.CheckReport[Int32] = @Testing.check_async(
    gen,
    (n, h) => {
      h.env().log_info("case=\{n}")
      let out : @Concurrent.Outcome[Int32, String] = @Concurrent.Outcome::Success(
        n * 2,
      )
      out.map(v => v == n + n && h.logs().len() == 1)
    },
    runs=20,
    seed=19UL,
  )
  assert_true(report.is_passed())
}

///|
test "check drives a stateful model: State.Queue preserves FIFO order under try_offer/poll" {
  let gen = @Testing.Gen::array_of(
    @Testing.Gen::int_between(-50, 50),
    max_len=40,
  )
  let report = @Testing.check(
    gen,
    xs => {
      let q : @State.Queue[Int32, String] = @State.Queue::unbounded()
      for x in xs {
        ignore(q.try_offer(x))
      }
      let out : Array[Int32] = []
      while q.poll() is Some(v) {
        out.push(v)
      }
      out == xs && q.size() == 0
    },
    runs=50,
    seed=7UL,
  )
  assert_true(report.is_passed())
}
