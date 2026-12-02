///|
async test "Wave5 Stream::changes_stream observes initial value, committed updates, and cleans up" {
  let sref : @Stm.TxSubscriptionRef[Int32] = @Stm.TxSubscriptionRef::new(10)
  let got_initial : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let collected : Ref[@Concurrent.Outcome[Array[Int32], String]] = {
    val: @Concurrent.Outcome::Success([]),
  }
  @async.with_task_group(group => {
    let reader = group.spawn(() => {
      collected.val = @Stream.Stream::changes_stream(sref)
        .tap(v => if v == 10 { ignore(got_initial.succeed(())) })
        .take(4)
        .run_collect()
    })
    ignore(got_initial.wait())
    // Aborted transaction must NOT appear in stream
    ignore(
      @Stm.run_tx(tx => {
        sref.set(tx, 999)
        tx.abort_tx()
      }),
    )
    // Committed updates appear in order
    ignore(@Stm.run_tx(tx => sref.set(tx, 20)))
    ignore(@Stm.run_tx(tx => ignore(sref.update(tx, n => n + 5))))
    ignore(@Stm.run_tx(tx => ignore(sref.get_and_set(tx, 30))))
    ignore(reader.wait())
  })
  assert_eq(collected.val, @Concurrent.Outcome::Success([10, 20, 25, 30]))

  // Verify subsequent updates work cleanly after unsubscribe (no leaked dead subscriber)
  let after = @Stm.run_tx(tx => {
    sref.set(tx, 40)
    sref.get(tx)
  })
  assert_eq(after, @Stm.TxStatus::Committed(40))
}

///|
async test "Wave5 Stream::run_into_pub_sub and Stream::to_pub_sub_scoped" {
  // run_into_pub_sub with shutdown_on_end=false keeps pubsub open
  let ps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::bounded(
    8,
  )
  let sub = ps.subscribe()
  let pub_res : @Concurrent.Outcome[Unit, String] = @Stream.Stream::from_view(
    [1, 2, 3][:],
  ).run_into_pub_sub(ps)
  assert_eq(pub_res, @Concurrent.Outcome::Success(()))
  assert_false(ps.is_shutdown())
  assert_eq(sub.take(), Some(1))
  assert_eq(sub.take(), Some(2))
  assert_eq(sub.take(), Some(3))
  ignore(ps.shutdown())

  // to_pub_sub_scoped allocates bounded pubsub, pumps in background, cleans up on scope close
  let scope = @Async.AsyncScope::new()
  let seen : Array[Int32] = []
  let ps_ref : Ref[@State.BackpressurePubSub[Int32]?] = { val: None, }
  @async.with_task_group(group => {
    let stream : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
      [10, 20, 30][:],
    )
    let scoped_ps = match stream.to_pub_sub_scoped(scope, group, capacity=8) {
      Success(p) => p
      other => fail("to_pub_sub_scoped failed: \{other.exit_status()}")
    }
    ps_ref.val = Some(scoped_ps)
    let s = scoped_ps.subscribe()
    for _ in 0..<3 {
      match s.take() {
        Some(v) => seen.push(v)
        None => fail("unexpected premature shutdown")
      }
    }
    let cfs = scope.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000)
    assert_eq(cfs.length(), 0)
  })
  assert_eq(seen, [10, 20, 30])
  assert_true(ps_ref.val.unwrap().is_shutdown())
}

///|
async test "Wave5 Channel::run_into_pub_sub*, Channel::to_pub_sub_scoped, and Channel::to_pub_sub_array_scoped" {
  // Channel::run_into_pub_sub
  let ps1 : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::bounded(
    8,
  )
  let sub1 = ps1.subscribe()
  let ch1 : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [5, 6, 7][:],
  )
  assert_eq(ch1.run_into_pub_sub(ps1), @Concurrent.Outcome::Success(()))
  assert_eq(sub1.take(), Some(5))
  assert_eq(sub1.take(), Some(6))
  assert_eq(sub1.take(), Some(7))
  ignore(ps1.shutdown())

  // Channel::run_into_pub_sub_array
  let ps2 : @State.BackpressurePubSub[Array[Int32]] = @State.BackpressurePubSub::bounded(
    8,
  )
  let sub2 = ps2.subscribe()
  let ch2 : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_stream(
    @Stream.Stream::from_arrays([[1, 2], [3, 4]][:]),
  )
  assert_eq(ch2.run_into_pub_sub_array(ps2), @Concurrent.Outcome::Success(()))
  assert_eq(sub2.take(), Some([1, 2]))
  assert_eq(sub2.take(), Some([3, 4]))
  ignore(ps2.shutdown())

  // Channel::to_pub_sub_scoped
  let scope1 = @Async.AsyncScope::new()
  let elem_out : Array[Int32] = []
  let ps3_ref : Ref[@State.BackpressurePubSub[Int32]?] = { val: None, }
  @async.with_task_group(group => {
    let ch : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
      [100, 200][:],
    )
    let ps = match ch.to_pub_sub_scoped(scope1, group, capacity=4) {
      Success(p) => p
      other => fail("Channel::to_pub_sub_scoped failed: \{other.exit_status()}")
    }
    ps3_ref.val = Some(ps)
    let sub = ps.subscribe()
    for _ in 0..<2 {
      elem_out.push(sub.take().unwrap())
    }
    let cfs = scope1.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000)
    assert_eq(cfs.length(), 0)
  })
  assert_eq(elem_out, [100, 200])
  assert_true(ps3_ref.val.unwrap().is_shutdown())

  // Channel::to_pub_sub_array_scoped
  let scope2 = @Async.AsyncScope::new()
  let chunk_out : Array[Array[Int32]] = []
  let ps4_ref : Ref[@State.BackpressurePubSub[Array[Int32]]?] = { val: None, }
  @async.with_task_group(group => {
    let ch : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_stream(
      @Stream.Stream::from_arrays([[7, 8], [9]][:]),
    )
    let ps = match ch.to_pub_sub_array_scoped(scope2, group, capacity=4) {
      Success(p) => p
      other =>
        fail("Channel::to_pub_sub_array_scoped failed: \{other.exit_status()}")
    }
    ps4_ref.val = Some(ps)
    let sub = ps.subscribe()
    for _ in 0..<2 {
      chunk_out.push(sub.take().unwrap())
    }
    let cfs = scope2.close_sequential(@Concurrent.ExitStatus::Succeeded, 5000)
    assert_eq(cfs.length(), 0)
  })
  assert_eq(chunk_out, [[7, 8], [9]])
  assert_true(ps4_ref.val.unwrap().is_shutdown())
}
