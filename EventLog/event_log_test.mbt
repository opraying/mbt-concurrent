///|
async test "EventJournal memory and KV-backed persistence, replay, compaction, and live changes" {
  let kv = @Persistence.KeyValueStore::memory()
  let journal = @EventLog.EventJournal::backed_by_kv(kv, prefix="orders:")

  let order_evt : @EventLog.EventDef[(String, Int32)] = @EventLog.EventDef::make(
    name="OrderUpdated",
    encode=p => {
      let obj : Map[String, @json.Json] = Map([])
      obj["id"] = @json.Json::string(p.0)
      obj["qty"] = @json.Json::number(p.1.to_double())
      @json.Json::object(obj)
    },
    decode=j => {
      match j {
        @json.Json::Object(obj) =>
          match (obj.get("id"), obj.get("qty")) {
            (Some(@json.Json::String(id)), Some(@json.Json::Number(q, ..))) =>
              Ok((id, q.to_int()))
            _ => Err("missing order fields")
          }
        _ => Err("expected object")
      }
    },
    primary_key=p => p.0,
  )
  let group = @EventLog.EventGroup::empty("orders").add(order_evt)
  assert_eq(group.names(), ["OrderUpdated"])

  let tc = @Concurrent.TestClock::new(start_ms=1000L)
  let log : @EventLog.EventLog[String] = @EventLog.EventLog::make(
    journal,
    on_store_error=se => se.to_string(),
    on_decode_error=msg => msg,
    clock=@Async.AsyncClock::from_test_clock(tc),
  )

  let seen : Array[(String, Int32)] = []
  ignore(
    log.on_event(order_evt, (val, _entry) => {
      seen.push(val)
      @Concurrent.Outcome::Success(())
    }),
  )
  // Keep only the latest entry per primary_key on compaction
  ignore(
    log.register_key_compactor("OrderUpdated", entries => {
      if entries.is_empty() {
        []
      } else {
        [entries[entries.length() - 1]]
      }
    }),
  )

  // Subscribe to live changes stream before emitting
  let live_ids : Ref[@Concurrent.Outcome[Array[Int64], Unit]] = {
    val: @Concurrent.Outcome::Success([]),
  }
  @async.with_task_group(tg => {
    let sub = tg.spawn(() => {
      live_ids.val = log.changes().map(e => e.id).take(3).run_collect()
    })
    while journal.subscriber_count() == 0 {
      @async.pause()
    }
    assert_true(log.emit(order_evt, ("ord-1", 1)).is_success())
    ignore(tc.adjust(10L))
    assert_true(log.emit(order_evt, ("ord-1", 5)).is_success())
    ignore(tc.adjust(10L))
    assert_true(log.emit(order_evt, ("ord-2", 2)).is_success())
    ignore(sub.wait())
  })
  assert_eq(live_ids.val, @Concurrent.Outcome::Success([1L, 2L, 3L]))
  assert_eq(seen, [("ord-1", 1), ("ord-1", 5), ("ord-2", 2)])

  // Compact per primary_key -> removes 1 superseded entry for ord-1
  assert_eq(log.compact_by_key(), @Concurrent.Outcome::Success(1))

  // Construct a fresh EventJournal + EventLog over the SAME kv store to verify durable replay
  let journal2 = @EventLog.EventJournal::backed_by_kv(kv, prefix="orders:")
  let log2 : @EventLog.EventLog[String] = @EventLog.EventLog::make(
    journal2,
    on_store_error=se => se.to_string(),
    on_decode_error=msg => msg,
  )
  let replayed : Array[(String, Int32)] = []
  ignore(
    log2.on_event(order_evt, (val, _entry) => {
      replayed.push(val)
      @Concurrent.Outcome::Success(())
    }),
  )
  assert_eq(log2.replay_from(after_id=0L), @Concurrent.Outcome::Success(2))
  assert_eq(replayed, [("ord-1", 5), ("ord-2", 2)])
}

///|
async test "EventJournal::memory entries_after and clear" {
  let j = @EventLog.EventJournal::memory()
  assert_true(
    j
    .write(
      event="A",
      primary_key="k1",
      payload=@json.Json::number(1.0),
      now_ms=10L,
    )
    .is_success(),
  )
  assert_true(
    j
    .write(
      event="A",
      primary_key="k2",
      payload=@json.Json::number(2.0),
      now_ms=20L,
    )
    .is_success(),
  )
  assert_eq(j.size(), @Concurrent.Outcome::Success(2))
  match j.entries_after(1L) {
    Success(arr) => {
      assert_eq(arr.length(), 1)
      assert_eq(arr[0].id, 2L)
    }
    _ => fail("expected entries_after success")
  }
  assert_eq(j.clear(), @Concurrent.Outcome::Success(()))
  assert_eq(j.size(), @Concurrent.Outcome::Success(0))
}
