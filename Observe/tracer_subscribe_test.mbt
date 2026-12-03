///|
test "Tracer::subscribe sees start, events and end of every span in order" {
  let tracer = @Observe.Tracer::new(rng=@Concurrent.Random::seeded(1UL))
  let log : Array[String] = []
  let sub = tracer.subscribe(event => {
    match event {
      SpanStarted(s) =>
        log.push("start:" + s.name() + ":" + s.is_ended().to_string())
      SpanEventAdded(s, e) => log.push("event:" + s.name() + ":" + e.name)
      SpanEnded(s) =>
        log.push("end:" + s.name() + ":" + s.is_ended().to_string())
    }
  })
  let root = tracer.start_span("root")
  let child = tracer.start_span("child", parent=root, sampled=false)
  child.add_event("e1")
  child.end()
  child.end() // idempotent: no second notification
  child.add_event("late") // ignored after end
  root.end()
  assert_eq(log, [
    "start:root:false", "start:child:false", "event:child:e1", "end:child:true",
    "end:root:true",
  ])
  // unsampled spans are not retained by the tracer, but subscribers see them
  assert_eq(tracer.completed_spans().length(), 1)
  assert_true(sub.unsubscribe())
  assert_false(sub.unsubscribe())
  tracer.with_span_sync("after", _ => ())
  assert_eq(log.length(), 5)
}

///|
test "Tracer::subscribe: several subscribers, removal during delivery is safe" {
  let tracer = @Observe.Tracer::new()
  let a : Ref[Int32] = { val: 0, }
  let b : Ref[Int32] = { val: 0, }
  let sub_b : Ref[@Observe.TracerSubscription?] = { val: None, }
  let _ = tracer.subscribe(_ => {
    a.val = a.val + 1
    if sub_b.val is Some(s) {
      ignore(s.unsubscribe())
    }
  })
  sub_b.val = Some(tracer.subscribe(_ => b.val = b.val + 1))
  tracer.start_span("x").end()
  // Delivery iterates a snapshot: b still got the start, then was removed.
  assert_eq(a.val, 2)
  assert_eq(b.val, 1)
}
