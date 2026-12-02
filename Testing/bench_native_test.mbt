///|
/// Native-only micro-benchmark harness for hot paths. Each test prints its timing
/// (`bench <name>: <ops> ops in <ms> ms`) and only asserts functional results, never
/// timings, so it stays deterministic. Run: `MBT_BENCH=1 moon test --target native --release -p
/// opraying/concurrent/Testing -f bench_native_test.mbt`.
fn report(name : String, ops : Int32, start_ms : Int64) -> Unit {
  let elapsed = @async.now() - start_ms
  println("bench \{name}: \{ops} ops in \{elapsed} ms")
}

///|
async test "bench Queue offer/take" {
  guard bench_enabled() else { return }
  let n = 100_000
  let q : @State.Queue[Int32, String] = @State.Queue::unbounded()
  let start = @async.now()
  for i in 0..<n {
    ignore(q.offer(i))
    ignore(q.take())
  }
  report("queue.offer_take.sequential", n, start)
  let bq : @State.Queue[Int32, String] = @State.Queue::bounded(16)
  let received : Ref[Int32] = { val: 0, }
  let start2 = @async.now()
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      for i in 0..<n {
        ignore(bq.offer(i))
      }
    })
    group.spawn_bg(() => {
      for _ in 0..<n {
        ignore(bq.take())
        received.val += 1
      }
    })
  })
  report("queue.bounded16.producer_consumer", n, start2)
  assert_eq(received.val, n)
}

///|
async test "bench Semaphore acquire/release" {
  guard bench_enabled() else { return }
  let n = 200_000
  let sem = @Async.MultiSemaphore::new(1)
  let start = @async.now()
  for _ in 0..<n {
    ignore(sem.acquire(1))
    sem.release(1)
  }
  report("semaphore.uncontended", n, start)
  let waiters = 5_000
  let done : Ref[Int32] = { val: 0, }
  let start2 = @async.now()
  @async.with_task_group(group => {
    for _ in 0..<waiters {
      group.spawn_bg(() => {
        let out : @Concurrent.Outcome[Unit, String] = sem.with_permits(1, () => {
          @async.pause()
          @Concurrent.Outcome::Success(())
        })
        if out is Success(_) {
          done.val += 1
        }
      })
    }
  })
  report("semaphore.contended_5000_waiters", waiters, start2)
  assert_eq(done.val, waiters)
  assert_eq(sem.available_permits(), 1)
}

///|
async test "bench Deferred succeed/wait" {
  guard bench_enabled() else { return }
  let n = 100_000
  let start = @async.now()
  let mut sum = 0
  for i in 0..<n {
    let d : @Async.Deferred[Int32, String] = @Async.Deferred::new()
    ignore(d.succeed(i))
    if d.wait() is ExitSuccess(v) {
      sum += v % 2
    }
  }
  report("deferred.succeed_wait", n, start)
  assert_eq(sum, n / 2)
}

///|
async test "bench fiber fork/join" {
  guard bench_enabled() else { return }
  let n = 10_000
  let start = @async.now()
  let mut sum = 0
  @async.with_task_group(group => {
    let fibers : Array[@Async.Fiber[Int32, String]] = []
    for i in 0..<n {
      fibers.push(
        @Async.Fiber::fork_outcome(group, () => @Concurrent.Outcome::Success(i)),
      )
    }
    for f in fibers {
      if f.join() is ExitSuccess(v) {
        sum += v
      }
    }
  })
  report("fiber.fork_join", n, start)
  assert_eq(sum, n * (n - 1) / 2)
}

///|
test "bench Scheduler schedule/flush" {
  guard bench_enabled() else { return }
  let n = 20_000
  let sched = @Async.Scheduler::default()
  let ran : Ref[Int32] = { val: 0, }
  let start = @async.now()
  for i in 0..<n {
    sched.schedule_task(() => ran.val += 1, priority=i % 3)
  }
  assert_eq(sched.flush(), n)
  report("scheduler.schedule_flush", n, start)
  assert_eq(ran.val, n)
}

///|
test "bench Duration math" {
  guard bench_enabled() else { return }
  let n = 1_000_000
  let start = @async.now()
  let mut acc = 0L
  for i in 0..<n {
    let d = @Concurrent.Duration::millis(i.to_int64())
      .add(@Concurrent.Duration::seconds(1L))
      .times(3L)
    match d.to_millis() {
      Some(ms) => acc = acc + ms % 7L
      None => ()
    }
  }
  report("duration.millis_add_times_to_millis", n, start)
  assert_true(acc >= 0L)
}
