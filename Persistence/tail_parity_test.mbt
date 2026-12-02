///|
async test "PersistedQueue: make_factory, is_dead_letter_cause, and layer_cleanup" {
  let kvs = @Persistence.KeyValueStore::memory()
  let factory = @Persistence.PersistedQueue::make_factory(kvs)
  let q1_out : @Concurrent.Outcome[
    @Persistence.PersistedQueue[String],
    @Persistence.StoreError,
  ] = factory.open(
    name="jobs",
    encode=fn(s) { s },
    decode=fn(s) { Ok(s) },
    max_attempts=3,
  )
  let q2_out : @Concurrent.Outcome[
    @Persistence.PersistedQueue[String],
    @Persistence.StoreError,
  ] = factory.open(
    name="emails",
    encode=fn(s) { s },
    decode=fn(s) { Ok(s) },
    max_attempts=3,
  )
  assert_true(q1_out is Success(_))
  assert_true(q2_out is Success(_))
  let q1 = q1_out.value_option().unwrap()
  let q2 = q2_out.value_option().unwrap()

  assert_true(q1.offer("job-1") is Success(_))
  assert_true(q2.offer("mail-1") is Success(_))
  assert_eq(q1.pending_count(), 1)
  assert_eq(q2.pending_count(), 1)

  // is_dead_letter_cause detection and immediate dead-lettering in take()
  let dl_cause : @Concurrent.Cause[String] = @Persistence.PersistedQueue::dead_letter_cause(
    reason="corrupt payload",
  )
  assert_true(@Persistence.PersistedQueue::is_dead_letter_cause(dl_cause))
  assert_false(
    @Persistence.PersistedQueue::is_dead_letter_cause(
      @Concurrent.Cause::fail("normal"),
    ),
  )

  let take_out = q1.take(
    fn(_v, _receipt) -> @Concurrent.Outcome[Unit, String] {
      @Concurrent.Outcome::from_cause(dl_cause, location="test")
    },
    on_store_error=fn(e) { e.to_string() },
  )
  assert_true(take_out is Defect(_))
  assert_eq(q1.dead_letter_count(), 1)
  assert_eq(q1.pending_count(), 0)

  // layer_cleanup requeues unacked in-flight entries on startup
  let receipt_out = q2.take_receipt()
  assert_true(receipt_out is Success(Some(_)))
  assert_eq(q2.in_flight_count(), 1)
  assert_eq(q2.pending_count(), 0)

  let cleanup_layer = @Persistence.PersistedQueue::layer_cleanup(q2)
  let scope = @Async.AsyncScope::new()
  let built = cleanup_layer.build_with_scope(scope)
  assert_true(built.is_success())
  assert_eq(q2.in_flight_count(), 0)
  assert_eq(q2.pending_count(), 1)
  ignore(scope.close(Succeeded, 5000))
  q1.shutdown()
  q2.shutdown()
}
