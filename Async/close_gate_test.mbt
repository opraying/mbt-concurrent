///|
async test "CloseGate: close wakes a pending race and releases after it ends" {
  let released : Ref[Int32] = { val: 0, }
  let gate = @Async.CloseGate::new(release=() => released.val += 1)
  let never : @Async.Deferred[Int32, Unit] = @Async.Deferred::new()
  @async.with_task_group(tg => {
    let pending = tg.spawn(() => gate.race(() => never.wait()))
    for _ in 0..<4 {
      @async.pause()
    }
    assert_eq(gate.in_flight(), 1)
    gate.close()
    // the handle is not released while a call is still in flight
    assert_eq(released.val, 0)
    assert_true(pending.wait() is None)
    assert_eq(gate.in_flight(), 0)
    assert_eq(released.val, 1)
  })
  gate.close()
  assert_eq(released.val, 1)
  assert_true(gate.is_closed())
  // a closed gate does not start the call
  let started : Ref[Bool] = { val: false, }
  assert_true(gate.race(() => started.val = true) is None)
  assert_false(started.val)
}

///|
async test "CloseGate: a call that finishes first returns its result" {
  let released : Ref[Bool] = { val: false, }
  let gate = @Async.CloseGate::new(release=() => released.val = true)
  assert_eq(gate.race(() => 42), Some(42))
  assert_false(released.val)
  // errors propagate
  let r = try {
    let _ : Int32? = gate.race(() => fail("boom"))
    false
  } catch {
    _ => true
  }
  assert_true(r)
  assert_eq(gate.in_flight(), 0)
  gate.close()
  assert_true(released.val)
}
