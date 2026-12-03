///|
// Retry semantics against Effect v4.1.7 (Effect.retry / retryOrElse /
// retry({ while, times })), captured with Schedule.recurs(3):
//   fail            attempts=4  ["Fail"]   (retryOrElse: fallback runs)
//   die             attempts=1  ["Die"]
//   interrupt       attempts=1  ["Interrupt"]
//   fail+die        attempts=1  (defects take precedence, no retry)
//   fail+interrupt  attempts=3  success (a typed failure is still retried)

///|
fn defect(msg : String) -> @Concurrent.Defect {
  { message: msg, location: "retry_semantics_oracle_test", }
}

///|
async test "retry: only typed failures are retried (Effect oracle)" {
  let n : Ref[Int32] = { val: 0, }
  let fail : @Concurrent.Outcome[Int32, String] = @Schedule.retry(
    @Schedule.StepSchedule::recurs(3),
    () => {
      n.val += 1
      Failure("e")
    },
  )
  assert_eq(fail, Failure("e"))
  assert_eq(n.val, 4)
  n.val = 0
  let die : @Concurrent.Outcome[Int32, String] = @Schedule.retry(
    @Schedule.StepSchedule::recurs(3),
    () => {
      n.val += 1
      Defect(defect("d"))
    },
  )
  assert_true(die is Defect(_))
  assert_eq(n.val, 1)
  n.val = 0
  let interrupted : @Concurrent.Outcome[Int32, String] = @Schedule.retry(
    @Schedule.StepSchedule::recurs(3),
    () => {
      n.val += 1
      Interrupted(UserRequested("stop"))
    },
  )
  assert_true(interrupted is Interrupted(_))
  assert_eq(n.val, 1)
}

///|
async test "retry_while and retry_times never retry defects or interruptions" {
  let n : Ref[Int32] = { val: 0, }
  let die : @Concurrent.Outcome[Int32, String] = @Schedule.retry_while(
    @Schedule.StepSchedule::recurs(3),
    _ => true,
    () => {
      n.val += 1
      Defect(defect("d"))
    },
  )
  assert_true(die is Defect(_))
  assert_eq(n.val, 1)
  n.val = 0
  let interrupted : @Concurrent.Outcome[Int32, String] = @Schedule.retry_times(
    3,
    () => {
      n.val += 1
      InterruptedWithCleanup(UserRequested("stop"), [])
    },
  )
  assert_true(interrupted is InterruptedWithCleanup(_, _))
  assert_eq(n.val, 1)
  n.val = 0
  let failed : @Concurrent.Outcome[Int32, String] = @Schedule.retry_while(
    @Schedule.StepSchedule::recurs(3),
    _ => true,
    () => {
      n.val += 1
      Failure("e")
    },
  )
  assert_eq(failed, Failure("e"))
  assert_eq(n.val, 4)
}

///|
async test "retry_or_else falls back only after typed failures" {
  let sched : @Schedule.StepSchedule[Int32, String] = @Schedule.StepSchedule::recurs(
    3,
  )
  let n : Ref[Int32] = { val: 0, }
  let fallbacks : Ref[Int32] = { val: 0, }
  let failed : @Concurrent.Outcome[String, String] = @Schedule.retry_or_else(
    sched,
    () => {
      n.val += 1
      Failure("e")
    },
    (err, out) => {
      fallbacks.val += 1
      Success("fallback:\{err}:\{out}")
    },
  )
  assert_eq(failed, Success("fallback:e:3"))
  assert_eq(n.val, 4)
  n.val = 0
  let die : @Concurrent.Outcome[String, String] = @Schedule.retry_or_else(
    sched,
    () => {
      n.val += 1
      Defect(defect("d"))
    },
    (err, out) => {
      fallbacks.val += 1
      Success("fallback:\{err}:\{out}")
    },
  )
  assert_true(die is Defect(_))
  n.val = 0
  let interrupted : @Concurrent.Outcome[String, String] = @Schedule.retry_or_else(
    sched,
    () => {
      n.val += 1
      Interrupted(UserRequested("stop"))
    },
    (err, out) => {
      fallbacks.val += 1
      Success("fallback:\{err}:\{out}")
    },
  )
  assert_true(interrupted is Interrupted(_))
  assert_eq(n.val, 1)
  assert_eq(fallbacks.val, 1)
}

///|
fn counted_task(
  n : Ref[Int32],
  cause_at : (Int32) -> @Concurrent.Cause[String]?,
) -> @Async.Task[Int32, String] {
  @Async.Task::make(() => {
    n.val += 1
    match cause_at(n.val) {
      Some(c) => ExitFailure(c)
      None => ExitSuccess(n.val)
    }
  })
}

///|
async test "retry_task follows Effect's findRecoverableError on mixed causes" {
  let sched : @Schedule.StepSchedule[Int32, String] = @Schedule.StepSchedule::recurs(
    3,
  )
  let n : Ref[Int32] = { val: 0, }
  // a defect alongside a failure: never retried
  let mixed_die = counted_task(n, _ => {
    Some(
      @Concurrent.Cause::fail("e").combine(@Concurrent.Cause::die(defect("d"))),
    )
  })
  match @Schedule.retry_task(mixed_die, sched).run() {
    ExitFailure(c) => assert_true(c.has_dies())
    ExitSuccess(_) => fail("expected failure")
  }
  assert_eq(n.val, 1)
  // a pure interruption: never retried
  n.val = 0
  let interrupted = counted_task(n, _ => {
    Some(@Concurrent.Cause::interrupt(UserRequested("stop")))
  })
  match @Schedule.retry_task(interrupted, sched).run() {
    ExitFailure(c) => assert_true(c.has_interrupt())
    ExitSuccess(_) => fail("expected failure")
  }
  assert_eq(n.val, 1)
  // a typed failure next to an interruption: retried (attempts=3, success)
  n.val = 0
  let mixed_interrupt = counted_task(n, i => {
    if i < 3 {
      Some(
        @Concurrent.Cause::fail("e").combine(
          @Concurrent.Cause::interrupt(UserRequested("child")),
        ),
      )
    } else {
      None
    }
  })
  assert_eq(@Schedule.retry_task(mixed_interrupt, sched).run(), ExitSuccess(3))
  assert_eq(n.val, 3)
  // retry_task_or_else: defects skip the fallback
  n.val = 0
  let die_only = counted_task(n, _ => Some(@Concurrent.Cause::die(defect("d"))))
  let fell_back : Ref[Bool] = { val: false, }
  let handled : @Async.Task[Int32, String] = @Schedule.retry_task_or_else(
    die_only,
    sched,
    (_e, _o) => {
      fell_back.val = true
      @Async.Task::make(() => ExitSuccess(0))
    },
  )
  match handled.run() {
    ExitFailure(c) => assert_true(c.has_dies())
    ExitSuccess(_) => fail("expected failure")
  }
  assert_false(fell_back.val)
  assert_eq(n.val, 1)
}
