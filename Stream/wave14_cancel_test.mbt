///|
async test "wave14: Sink::race propagates external cancellation after first sink fails" {
  let failed_first : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  let never_gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  let s1 : @Stream.Sink[Int32, Int32, String] = @Stream.Sink::fail("left boom")
  let s2 : @Stream.Sink[Int32, Int32, String] = @Stream.Sink::from_async(() => {
    ignore(failed_first.succeed(()))
    ignore(never_gate.wait())
    @Concurrent.Outcome::Success(99)
  })
  let stream : @Stream.Stream[Int32, String] = @Stream.Stream::from_array([1, 2])
  @async.with_task_group(group => {
    let t = group.spawn(no_wait=true, allow_failure=true, () => {
      stream.run(s1.race(s2))
    })
    ignore(failed_first.wait())
    @async.pause()
    t.cancel()
    let out = t.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("outer cancelled"))
    }
    assert_true(out is Interrupted(_))
  })
}

///|
async test "wave14: Stream::timeout with infinity propagates external cancellation" {
  let pulled : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  let src : @Stream.Stream[Int32, String] = @Stream.Stream::from_async(() => {
    ignore(pulled.succeed(()))
    ignore(gate.wait())
    @Concurrent.Outcome::Success(1)
  })
  let tc = @Concurrent.TestClock::new(start_ms=0L)
  let clock = @Async.AsyncClock::from_test_clock(tc)
  let s = src.timeout(@Concurrent.Duration::infinity(), clock~)
  @async.with_task_group(group => {
    let t = group.spawn(no_wait=true, allow_failure=true, () => s.run_collect())
    ignore(pulled.wait())
    @async.pause()
    t.cancel()
    let out = t.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("outer cancelled"))
    }
    assert_true(out is Interrupted(_))
  })
}

///|
async test "wave14: Stream::interrupt_when propagates external cancellation instead of End" {
  let pulled : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  let signal : @Async.Deferred[Unit, Unit] = @Async.Deferred::make()
  let src : @Stream.Stream[Int32, String] = @Stream.Stream::from_async(() => {
    ignore(pulled.succeed(()))
    ignore(gate.wait())
    @Concurrent.Outcome::Success(1)
  })
  let s = src.interrupt_when(signal)
  @async.with_task_group(group => {
    let t = group.spawn(no_wait=true, allow_failure=true, () => s.run_collect())
    ignore(pulled.wait())
    @async.pause()
    t.cancel()
    let out = t.wait() catch {
      _ => @Concurrent.Outcome::Interrupted(UserRequested("outer cancelled"))
    }
    assert_true(out is Interrupted(_))
  })
}
