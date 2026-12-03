///|
/// A scripted PersistedQueueStore that records what the queue asks of it.
fn pqs_fake(
  log : Array[String],
  elements : Array[(String, String)],
) -> @Persistence.PersistedQueueStore {
  @Persistence.PersistedQueueStore::new(
    offer=fn(o) noraise {
      log.push(
        "offer \{o.name} \{o.element} custom=\{o.is_custom_id} delayed=\{o.delay is Some(_)} \{@debug.to_string(o.deduplicate)}",
      )
      elements.push((o.id, o.element))
      Success(())
    },
    poll=fn(name, max_attempts, retry_delay) noraise {
      if elements.is_empty() {
        return Success(None)
      }
      let (id, element) = elements.remove(0)
      log.push("poll \{name} max=\{max_attempts} id=\{id}")
      Success(
        Some(
          @Persistence.PersistedQueueClaim::new(id~, attempts=2, element~, settle=fn(
            s,
          ) noraise {
            let extra = match s {
              Failed(_, delay=None) =>
                " retry_in=\{@debug.to_string(retry_delay(2).to_millis())}"
              _ => ""
            }
            log.push("settle \{id} \{@debug.to_string(s)}\{extra}")
            Success(())
          }),
        ),
      )
    },
    cleanup=fn(ttl, failed) noraise {
      log.push("cleanup \{ttl is Some(_)} \{failed is Some(_)}")
      Success(0)
    },
    poll_interval=@Concurrent.Duration::millis(5L),
  )
}

///|
fn pqs_decode_int(s : String) -> Result[Int32, String] {
  if s.is_empty() || !s.iter().all(c => c >= '0' && c <= '9') {
    return Err("not a number: " + s)
  }
  let mut n = 0
  for c in s {
    n = n * 10 + (c.to_int() - '0'.to_int())
  }
  Ok(n)
}

///|
async test "PersistedQueue::from_store routes offers, claims and settlements to the store" {
  let log : Array[String] = []
  let elements : Array[(String, String)] = []
  let factory = @Persistence.PersistedQueue::make_factory_from_store(
    pqs_fake(log, elements),
  )
  guard factory.open(
      name="jobs",
      encode=(n : Int32) => n.to_string(),
      decode=pqs_decode_int,
      max_attempts=4,
    )
    is Success(q) else {
    fail("open failed")
  }
  // generated ids are UUIDs; an infinite delay stores nothing
  guard q.offer(1) is Success(generated) else { fail("offer failed") }
  assert_eq(generated.length(), 36)
  guard q.offer(9, delay=@Concurrent.Duration::infinity()) is Success(_) else {
    fail("offer failed")
  }
  guard q.offer(2, id="custom", deduplicate=UntilExecuted) is Success("custom") else {
    fail("offer failed")
  }
  guard q.offer(3, delay=@Concurrent.Duration::millis(10L)) is Success(_) else {
    fail("offer failed")
  }
  assert_eq(log, [
    "offer jobs 1 custom=false delayed=false UntilRemoved", "offer jobs 2 custom=true delayed=false UntilExecuted",
    "offer jobs 3 custom=false delayed=true UntilRemoved",
  ])
  log.clear()
  // success completes, a failure retries with the default delay, an
  // interruption releases the claim
  let ok : @Concurrent.Outcome[Int32?, String] = q.take(
    fn(n, _r) { Success(n * 10) },
    on_store_error=e => "\{e}",
  )
  assert_eq(ok, Success(Some(10)))
  let failed : @Concurrent.Outcome[Int32?, String] = q.take(
    fn(_n, _r) { Failure("bad") },
    on_store_error=e => "\{e}",
  )
  assert_eq(failed, Failure("bad"))
  let receipt = match q.take_receipt() {
    Success(Some(r)) => r
    _ => fail("no receipt")
  }
  assert_eq(receipt.payload, 3)
  assert_eq(receipt.attempts, 2)
  assert_eq(q.in_flight_count(), 1)
  assert_eq(q.nack(receipt.id, requeue=false), Success(true))
  assert_eq(q.nack(receipt.id), Success(false))
  assert_eq(q.in_flight_count(), 0)
  assert_eq(log[0], "poll jobs max=4 id=\{generated}")
  assert_eq(log[1], "settle \{generated} Completed")
  assert_eq(log[2], "poll jobs max=4 id=custom")
  assert_eq(
    log[3],
    "settle custom Failed(\"Error: PersistedQueue::take handler failed\", delay=None) retry_in=Some(2000)",
  )
  assert_true(
    log[5].has_suffix("DeadLettered(\"Error: PersistedQueue::nack\")"),
  )
  // a payload that never decodes is dead-lettered and skipped
  log.clear()
  elements.push(("poison", "oops"))
  elements.push(("good", "7"))
  match q.try_take() {
    Success(Some(r)) => assert_eq(r.payload, 7)
    _ => fail("expected the good element")
  }
  assert_eq(log[1], "settle poison DeadLettered(\"Error: not a number: oops\")")
  assert_eq(q.ack("good"), Success(true))
  // store-backed queues have no peek / dead_letters / clear
  assert_true(q.peek() is Failure(BackendError(_)))
  assert_true(q.dead_letters() is Failure(BackendError(_)))
  assert_eq(q.cleanup(), Success(0))
  assert_eq(
    q.cleanup(time_to_live=@Concurrent.Duration::seconds(1L)),
    Success(0),
  )
  assert_eq(log[log.length() - 1], "cleanup true false")
}

///|
test "persisted_queue_default_retry_delay is Effect's capped exponential" {
  let secs = [1, 2, 3, 9, 10].map(a => {
    @Persistence.persisted_queue_default_retry_delay(a)
    .to_millis()
    .unwrap_or(-1L) /
    1000L
  })
  assert_eq(secs, [1L, 2L, 4L, 256L, 300L])
}
