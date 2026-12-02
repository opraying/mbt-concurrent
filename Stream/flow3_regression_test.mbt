///|
/// A pull source fed one chunk at a time through an async queue; `""` / empty
/// bytes end the stream. A pull parks in `Queue::get` until data arrives, so
/// cancelling it is deterministic.
fn[A] flow3_queue_stream(q : @aqueue.Queue[A?]) -> @Stream.Stream[A, String] {
  @Stream.Stream::from_pull((_scope, _group) => {
    @Stream.Pull::new(() => {
      match q.get() {
        Some(v) => Emit([v])
        None => End
      }
    })
  })
}

///|
/// Run `pull.next()` on a separate task, cancel it while it is parked, and return
/// the step it reported.
async fn[A, E] flow3_cancelled_pull(
  pull : @Stream.Pull[A, E],
) -> @Stream.PullStep[A, E] {
  let out : Ref[@Stream.PullStep[A, E]?] = { val: None, }
  @async.with_task_group(g => {
    let t = g.spawn(allow_failure=true, () => out.val = Some(pull.next()))
    @async.pause()
    @async.pause()
    t.cancel()
    ignore(t.wait()) catch {
      _ => ()
    }
  })
  match out.val {
    Some(step) => step
    None => Halt(@Concurrent.Cause::interrupt(UserRequested("cancelled")))
  }
}

///|
async test "split_lines keeps its buffer and stays open across a cancelled pull" {
  let q : @aqueue.Queue[String?] = @aqueue.Queue(kind=Unbounded)
  let res = flow3_queue_stream(q)
    .split_lines()
    .with_pull(pull => {
      q.put(Some("ab\ncd"))
      assert_eq(pull.next(), Emit(["ab"]))
      let step = flow3_cancelled_pull(pull)
      guard step is Halt(c) && c.is_interrupted_only() else {
        fail("expected an interrupt halt, got \{step}")
      }
      q.put(Some("ef\ngh"))
      assert_eq(pull.next(), Emit(["cdef"]))
      q.put(None)
      assert_eq(pull.next(), Emit(["gh"]))
      assert_eq(pull.next(), End)
      @Concurrent.Outcome::Success(())
    })
  assert_eq(res, @Concurrent.Outcome::Success(()))
}

///|
async test "decode_utf8 keeps a split code point across a cancelled pull" {
  let q : @aqueue.Queue[Bytes?] = @aqueue.Queue(kind=Unbounded)
  let euro = @utf8.encode("€")
  let res = flow3_queue_stream(q)
    .decode_utf8(on_invalid=m => m)
    .with_pull(pull => {
      q.put(Some(Bytes::from_array([b'a', euro[0]])))
      assert_eq(pull.next(), Emit(["a"]))
      let step = flow3_cancelled_pull(pull)
      guard step is Halt(c) && c.is_interrupted_only() else {
        fail("expected an interrupt halt, got \{step}")
      }
      q.put(Some(Bytes::from_array([euro[1], euro[2]])))
      assert_eq(pull.next(), Emit(["€"]))
      q.put(None)
      assert_eq(pull.next(), End)
      @Concurrent.Outcome::Success(())
    })
  assert_eq(res, @Concurrent.Outcome::Success(()))
}

///|
async test "ndjson_decode stays open across a cancelled pull" {
  let q : @aqueue.Queue[String?] = @aqueue.Queue(kind=Unbounded)
  let res = flow3_queue_stream(q)
    .ndjson_decode(on_invalid=m => m)
    .with_pull(pull => {
      q.put(Some("1\n{\"a\":"))
      assert_eq(pull.next(), Emit([Json::number(1)]))
      let step = flow3_cancelled_pull(pull)
      guard step is Halt(c) && c.is_interrupted_only() else {
        fail("expected an interrupt halt, got \{step}")
      }
      q.put(Some("2}\n"))
      assert_eq(pull.next(), Emit([{ "a": Json::number(2) }]))
      q.put(None)
      assert_eq(pull.next(), End)
      @Concurrent.Outcome::Success(())
    })
  assert_eq(res, @Concurrent.Outcome::Success(()))
}

///|
async test "an upstream interrupt halt still terminates split_lines" {
  let s : @Stream.Stream[String, String] = @Stream.Stream::from_view(
    ["a\nb"][:],
  ).concat(
    @Stream.Stream::fail_cause(
      @Concurrent.Cause::interrupt(UserRequested("up")),
    ),
  )
  let res = s
    .split_lines()
    .with_pull(pull => {
      assert_eq(pull.next(), Emit(["a"]))
      guard pull.next() is Halt(_) else { fail("expected halt") }
      assert_eq(pull.next(), End)
      @Concurrent.Outcome::Success(())
    })
  assert_eq(res, @Concurrent.Outcome::Success(()))
}

///|
/// Pull every remaining step of `pull` until `End`/`Halt`, concatenating chunks.
async fn[A, E] flow3_drain(pull : @Stream.Pull[A, E]) -> Array[A] {
  let out : Array[A] = []
  for ;; {
    match pull.next() {
      Emit(c) => out.append(c)
      End => break
      Halt(c) => fail("unexpected halt: \{c.size()} reasons")
    }
  }
  out
}

///|
async test "decompress_gzip keeps decoder state across a cancelled pull" {
  let text = "hello cancellation-safe gzip decoder"
  let src : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
    [@utf8.encode(text)][:],
  )
  let gz = match src.compress_gzip().mk_bytes() {
    Success(b) => b
    other => fail("compress failed: \{other}")
  }
  // Only the 10-byte member header: the decoder needs more input and parks.
  let half = 10
  let first = Bytes::from_array(FixedArray::makei(half, i => gz[i]))
  let second = Bytes::from_array(
    FixedArray::makei(gz.length() - half, i => gz[half + i]),
  )
  let q : @aqueue.Queue[Bytes?] = @aqueue.Queue(kind=Unbounded)
  let res = flow3_queue_stream(q)
    .decompress_gzip(on_invalid=m => m)
    .with_pull(pull => {
      q.put(Some(first))
      let step = flow3_cancelled_pull(pull)
      guard step is Halt(c) && c.is_interrupted_only() else {
        fail("expected an interrupt halt, got \{step}")
      }
      q.put(Some(second))
      q.put(None)
      let out = flow3_drain(pull)
      let all : Array[Byte] = []
      for b in out {
        for x in b {
          all.push(x)
        }
      }
      @Concurrent.Outcome::Success(@utf8.decode(Bytes::from_array(all)))
    })
  assert_eq(res, @Concurrent.Outcome::Success(text))
}

///|
async test "take_right keeps its window across a cancelled pull" {
  let q : @aqueue.Queue[Int32?] = @aqueue.Queue(kind=Unbounded)
  let res = flow3_queue_stream(q)
    .take_right(2)
    .with_pull(pull => {
      q.put(Some(1))
      q.put(Some(2))
      q.put(Some(3))
      let step = flow3_cancelled_pull(pull)
      guard step is Halt(c) && c.is_interrupted_only() else {
        fail("expected an interrupt halt, got \{step}")
      }
      q.put(Some(4))
      q.put(None)
      @Concurrent.Outcome::Success(flow3_drain(pull))
    })
  assert_eq(res, @Concurrent.Outcome::Success([3, 4]))
}

///|
async test "from_queue drains buffered items per pull and survives a cancelled pull" {
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(16)
  let res = @Stream.Stream::from_queue(q.as_dequeue(), max_chunk_size=3).with_pull(pull => {
      for i in 1..<=5 {
        ignore(q.offer(i))
      }
      assert_eq(pull.next(), Emit([1, 2, 3]))
      assert_eq(pull.next(), Emit([4, 5]))
      let step = flow3_cancelled_pull(pull)
      guard step is Halt(c) && c.is_interrupted_only() else {
        fail("expected an interrupt halt, got \{step}")
      }
      ignore(q.offer(6))
      ignore(q.end())
      assert_eq(pull.next(), Emit([6]))
      assert_eq(pull.next(), End)
      @Concurrent.Outcome::Success(())
    },
  )
  assert_eq(res, @Concurrent.Outcome::Success(()))
}

///|
async test "acquire_release resources are released once on early Sink exit and on cancellation" {
  let log : Array[String] = []
  let res : @Stream.Stream[Int32, String] = @Stream.Stream::scoped_acquire_release(
    () => {
      log.push("acquire")
      @Concurrent.Outcome::Success(1)
    },
    (_r, _exit) => {
      log.push("release")
      Ok(())
    },
  )
  // Early termination by the sink: head stops after the first element of an
  // infinite stream.
  let infinite = res.flat_map(_ => @Stream.Stream::range(0, 2_000_000_000))
  assert_eq(infinite.run_head(), @Concurrent.Outcome::Success(Some(0)))
  assert_eq(log, ["acquire", "release"])
  // Cancellation of the consuming task while the stream is parked.
  log.clear()
  let q : @aqueue.Queue[Int32?] = @aqueue.Queue(kind=Unbounded)
  let parked = res.flat_map(_ => flow3_queue_stream(q))
  @async.with_task_group(g => {
    let t = g.spawn(allow_failure=true, () => ignore(parked.run_count()))
    for _ in 0..<5 {
      @async.pause()
    }
    assert_eq(log, ["acquire"])
    t.cancel()
    ignore(t.wait()) catch {
      _ => ()
    }
  })
  assert_eq(log, ["acquire", "release"])
}
