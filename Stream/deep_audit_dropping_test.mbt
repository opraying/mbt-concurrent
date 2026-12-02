///|
async test "deep audit regression: to_queue into dropping queue keeps going and ends the queue" {
  let q : @State.Queue[Int32, String] = @State.Queue::dropping(2)
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    0,
    10,
    chunk_size=1,
  )
  assert_eq(s.to_queue(q.as_enqueue()), @Concurrent.Outcome::Success(()))
  assert_true(!q.is_open())
  assert_eq(q.take_all(), [0, 1])
  assert_true(q.take() is Done)
  // Sink::from_queue behaves the same way
  let q2 : @State.Queue[Int32, String] = @State.Queue::dropping(3)
  assert_eq(
    s.run(@Stream.Sink::from_queue(q2.as_enqueue())),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(q2.take_all(), [0, 1, 2])
  assert_true(q2.take() is Done)
  // Channel::to_queue
  let q3 : @State.Queue[Int32, String] = @State.Queue::dropping(1)
  assert_eq(
    s.to_channel().to_queue(q3.as_enqueue()),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(q3.take_all(), [0])
  assert_true(q3.take() is Done)
  // a closed queue still stops the stream early
  let q4 : @State.Queue[Int32, String] = @State.Queue::bounded(4)
  ignore(q4.end())
  let pulled : Ref[Int32] = { val: 0, }
  assert_eq(
    s.tap(_ => pulled.val += 1).to_queue(q4.as_enqueue(), end_on_complete=false),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(pulled.val, 1)
}

///|
async test "deep audit regression: to_pubsub into dropping pubsub keeps going" {
  let ps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::dropping(
    2,
  )
  let sub = ps.subscribe()
  let pulled : Ref[Int32] = { val: 0, }
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    0,
    10,
    chunk_size=1,
  )
  assert_eq(
    s.tap(_ => pulled.val += 1).to_pubsub(ps),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(pulled.val, 10)
  assert_eq(sub.take_up_to(10), [0, 1])
  let ps2 : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::dropping(
    1,
  )
  let sub2 = ps2.subscribe()
  assert_eq(
    s.run(@Stream.Sink::from_pubsub(ps2)),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(sub2.take_up_to(10), [0])
  let ps3 : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::dropping(
    1,
  )
  let sub3 = ps3.subscribe()
  assert_eq(s.to_channel().to_pubsub(ps3), @Concurrent.Outcome::Success(()))
  assert_eq(sub3.take_up_to(10), [0])
  assert_true(ps3.is_open())
  ignore(ps3.shutdown())
  assert_true(!ps3.is_open())
}
