///|
async test "wave16 PersistedQueue::take_receipt wakes up for delayed item without async_clock" {
  let kv = @Persistence.KeyValueStore::memory()
  let q : @Persistence.PersistedQueue[String] = match
    @Persistence.PersistedQueue::open(
      store=kv,
      encode=s => s,
      decode=s => Ok(s),
      prefix="wave16:delayed:",
    ) {
    Success(q) => q
    _ => fail("open failed")
  }
  assert_true(
    q.offer("later", delay=@Concurrent.Duration::millis(20L)) is Success(_),
  )
  match q.take_receipt() {
    Success(Some(r)) => {
      assert_eq(r.payload, "later")
      assert_eq(q.ack(r.id), Success(true))
    }
    _ => fail("expected delayed receipt")
  }
  q.shutdown()
}

///|
async test "wave16 KeyValueStore::memory CAS maintains binary flag" {
  let kv = @Persistence.KeyValueStore::memory()
  let raw = b"\xff\xfe"
  assert_eq(kv.set_bytes("k1", raw), Success(()))
  assert_eq(
    kv.compare_and_set_bytes("k1", expected=Some(raw), new_value=None),
    Success(true),
  )
  assert_eq(
    kv.compare_and_set("k1", expected=None, new_value=Some("hello")),
    Success(true),
  )
  assert_eq(kv.get("k1"), Success(Some("hello")))

  // String CAS overwriting bytes clears binary flag.
  assert_eq(kv.set_bytes("k2", b"abc"), Success(()))
  assert_eq(
    kv.compare_and_set("k2", expected=Some("abc"), new_value=Some("xyz")),
    Success(true),
  )
  assert_eq(kv.get("k2"), Success(Some("xyz")))

  // modify_atomic overwriting bytes clears binary flag.
  assert_eq(kv.set_bytes("k4", b"hello"), Success(()))
  assert_eq(kv.modify_atomic("k4", _ => Some("world")), Success(Some("world")))
  assert_eq(kv.get("k4"), Success(Some("world")))
}

///|
async test "wave16 PersistedQueueClaim::settle and remote_settle remain retriable after failure" {
  let calls : Ref[Int32] = { val: 0, }
  let claim = @Persistence.PersistedQueueClaim::new(
    id="c1",
    attempts=1,
    element="1",
    settle=_s => {
      calls.val = calls.val + 1
      if calls.val == 1 {
        @Concurrent.Outcome::Failure(
          @Persistence.StoreError::BackendError("transient"),
        )
      } else {
        @Concurrent.Outcome::Success(())
      }
    },
  )
  assert_true(claim.settle(Completed) is Failure(_))
  assert_eq(calls.val, 1)
  assert_eq(claim.settle(Completed), Success(()))
  assert_eq(calls.val, 2)
  // After succeeding once, further calls are idempotent no-ops.
  assert_eq(claim.settle(Completed), Success(()))
  assert_eq(calls.val, 2)

  // End-to-end via remote store: failed ack leaves claim retriable.
  let ack_calls : Ref[Int32] = { val: 0, }
  let polled : Ref[Bool] = { val: false, }
  let store = @Persistence.PersistedQueueStore::new(
    offer=_o => Success(()),
    poll=(_name, _max, _retry) => {
      if polled.val {
        return Success(None)
      }
      polled.val = true
      Success(
        Some(
          @Persistence.PersistedQueueClaim::new(
            id="r1",
            attempts=1,
            element="hello",
            settle=_s => {
              ack_calls.val = ack_calls.val + 1
              if ack_calls.val == 1 {
                Failure(@Persistence.StoreError::BackendError("retry me"))
              } else {
                Success(())
              }
            },
          ),
        ),
      )
    },
    cleanup=(_ttl, _fttl) => Success(0),
  )
  let q : @Persistence.PersistedQueue[String] = @Persistence.PersistedQueue::from_store(
    store,
    name="q",
    encode=s => s,
    decode=s => Ok(s),
  )
  let receipt = match q.try_take() {
    Success(Some(r)) => r
    _ => fail("expected receipt")
  }
  assert_true(q.ack(receipt.id) is Failure(_))
  assert_eq(q.ack(receipt.id), Success(true))
  assert_eq(ack_calls.val, 2)
}

///|
async test "wave16 remote_finish_take dead-letters PersistedQueue::dead_letter_cause Defects" {
  let settlements : Array[String] = []
  let polled : Ref[Bool] = { val: false, }
  let store = @Persistence.PersistedQueueStore::new(
    offer=_o => Success(()),
    poll=(_name, _max, _retry) => {
      if polled.val {
        return Success(None)
      }
      polled.val = true
      Success(
        Some(
          @Persistence.PersistedQueueClaim::new(
            id="dl1",
            attempts=1,
            element="bad-msg",
            settle=s => {
              match s {
                DeadLettered(msg) => settlements.push("dead:" + msg)
                Failed(msg, ..) => settlements.push("failed:" + msg)
                Completed => settlements.push("completed")
                Released => settlements.push("released")
              }
              Success(())
            },
          ),
        ),
      )
    },
    cleanup=(_ttl, _fttl) => Success(0),
  )
  let q : @Persistence.PersistedQueue[String] = @Persistence.PersistedQueue::from_store(
    store,
    name="q-dl",
    encode=s => s,
    decode=s => Ok(s),
  )
  let out : @Concurrent.Outcome[Unit?, String] = q.take(
    (_payload, _receipt) => {
      @Concurrent.Outcome::from_cause(
        @Persistence.PersistedQueue::dead_letter_cause(reason="poison payload"),
      )
    },
    on_store_error=e => "\{e}",
  )
  assert_true(out is Defect(_))
  assert_eq(settlements.length(), 1)
  assert_true(settlements[0].has_prefix("dead:"))
}
