///|
test "Take constructors, PullStep roundtrip, map, predicates, and Show" {
  let c : @Stream.Take[Int32, String] = @Stream.Take::chunk([1, 2, 3][:])
  assert_true(c.is_chunk())
  assert_false(c.is_end())
  assert_false(c.is_halt())
  assert_false(c.is_failure())
  assert_eq(c.map(x => x * 10), @Stream.Take::chunk([10, 20, 30][:]))

  let s : @Stream.Take[Int32, String] = @Stream.Take::single(42)
  assert_eq(s, @Stream.Take::Chunk([42]))
  assert_eq(@Stream.Take::from_pull_step(s.to_pull_step()), s)

  let e : @Stream.Take[Int32, String] = @Stream.Take::end()
  assert_true(e.is_end())
  assert_false(e.is_chunk())
  assert_false(e.is_halt())
  assert_false(e.is_failure())
  assert_eq(e.to_pull_step(), @Stream.PullStep::End)
  assert_eq(@Stream.Take::from_pull_step(@Stream.PullStep::End), e)

  let f : @Stream.Take[Int32, String] = @Stream.Take::fail("bad")
  assert_true(f.is_halt())
  assert_true(f.is_failure())
  assert_false(f.is_chunk())
  assert_false(f.is_end())
  assert_eq(@Stream.Take::from_pull_step(f.to_pull_step()), f)

  let d : @Stream.Take[Int32, String] = @Stream.Take::die({
    message: "crash",
    location: "test",
  })
  assert_true(d.is_halt())
  assert_false(d.is_failure())
  assert_true("\{d}".contains("Halt"))

  let fc : @Stream.Take[Int32, String] = @Stream.Take::fail_cause(
    @Concurrent.Cause::fail("c1"),
  )
  assert_true(fc.is_failure())
}

///|
async test "Channel: write, write_chunk, flat_map, map_out, map_done, map_error, concat_map, run_collect, run_drain" {
  let ch : @Stream.Channel[Int32, Unit, String, Unit, String, Unit] = @Stream.Channel::write(
      1,
    )
    .flat_map(_ => @Stream.Channel::write_chunk([2, 3][:]))
    .flat_map(_ => @Stream.Channel::succeed("finished"))
    .map_out(x => x * 10)
    .map_out_chunks(vs => {
      let out : Array[Int32] = []
      for v in vs {
        out.push(v + 1)
      }
      out
    })
    .map_done(s => s + "!")
  let res = ch.run_collect()
  assert_eq(res, @Concurrent.Outcome::Success(([11, 21, 31], "finished!")))

  let drained = ch.run_drain()
  assert_eq(drained, @Concurrent.Outcome::Success("finished!"))

  let failed : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::fail(
    404,
  ).map_error(code => "err-\{code}")
  assert_eq(failed.run_drain(), @Concurrent.Outcome::Failure("err-404"))

  let expanded : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::write_chunk(
    [1, 2, 3][:],
  ).concat_map(n => @Stream.Channel::write_chunk([n, n * 10][:]))
  let exp_out = expanded.run_collect()
  assert_eq(exp_out, @Concurrent.Outcome::Success(([1, 10, 2, 20, 3, 30], ())))
}

///|
async test "Channel: read_or_fail, pipe_to, pipe_to_or_fail, contramap_in, ensuring" {
  fn double_loop() -> @Stream.Channel[Int32, Int32, String, String, Int32, Unit] {
    fn go(
      count : Int32,
    ) -> @Stream.Channel[Int32, Int32, String, String, Int32, Unit] {
      @Stream.Channel::read_or_fail(step => {
        match step {
          Emit(chunk) => {
            let doubled : Array[Int32] = []
            for x in chunk {
              doubled.push(x * 2)
            }
            @Stream.Channel::write_chunk(doubled[:]).flat_map(_ => {
              go(count + chunk.length())
            })
          }
          Done(_) => @Stream.Channel::succeed(count)
          Halt(c) => @Stream.Channel::fail_cause(c)
        }
      })
    }
    go(0)
  }

  let finalized : Ref[Bool] = { val: false, }
  let upstream : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::write_chunk(
    [1, 2, 3, 4][:],
  ).ensuring(_status => {
    finalized.val = true
    Ok(())
  })
  let piped = upstream.pipe_to(double_loop())
  let res = piped.run_collect()
  assert_eq(res, @Concurrent.Outcome::Success(([2, 4, 6, 8], 4)))
  assert_true(finalized.val)

  // contramap_in adapts incoming Int32 -> Int32 (+1) before double_loop
  let adapted = @Stream.Channel::write_chunk([1, 2, 3][:]).pipe_to(
    double_loop().contramap_in(x => x + 1),
  )
  assert_eq(adapted.run_collect(), @Concurrent.Outcome::Success(([4, 6, 8], 3)))

  // pipe_to_or_fail propagates upstream error directly even if downstream ignores Halt
  let swallow : @Stream.Channel[Int32, Int32, String, String, String, Unit] = @Stream.Channel::read_or_fail(_step => {
      @Stream.Channel::succeed("swallowed")
    },
  )
  let err_up : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::fail(
    "upstream-boom",
  )
  let p_res = err_up.pipe_to_or_fail(swallow).run_collect()
  assert_eq(p_res, @Concurrent.Outcome::Failure("upstream-boom"))
}

///|
async test "Channel: from_stream, to_stream, to_sink, and from_queue" {
  // Stream -> Channel -> Stream roundtrip
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [10, 20, 30][:],
  )
  let roundtrip = @Stream.Channel::from_stream(s)
    .map_out(x => x + 5)
    .to_stream()
    .run_collect()
  assert_eq(roundtrip, @Concurrent.Outcome::Success([15, 25, 35]))

  // Channel -> Sink (sum consumer)
  fn sum_channel(
    acc : Int32,
  ) -> @Stream.Channel[Unit, Int32, String, String, Int32, Unit] {
    @Stream.Channel::read_or_fail(step => {
      match step {
        Emit(chunk) => {
          let mut next = acc
          for x in chunk {
            next = next + x
          }
          sum_channel(next)
        }
        Done(_) => @Stream.Channel::succeed(acc)
        Halt(c) => @Stream.Channel::fail_cause(c)
      }
    })
  }
  let sink_res = @Stream.Stream::from_view([1, 2, 3, 4, 5][:]).run(
    sum_channel(0).to_sink(),
  )
  assert_eq(sink_res, @Concurrent.Outcome::Success(15))

  // Channel::from_queue
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(8)
  let enq = q.as_enqueue()
  ignore(enq.offer(7))
  ignore(enq.offer(8))
  ignore(enq.offer(9))
  ignore(enq.end())
  let q_res = @Stream.Channel::from_queue(q.as_dequeue()).run_collect()
  assert_eq(q_res, @Concurrent.Outcome::Success(([7, 8, 9], ())))
}

///|
async test "Channel::acquire_use_release, catch_all, and Stream/Sink channel bridges" {
  let released : Ref[Bool] = { val: false, }
  let ch : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::acquire_use_release(
    "ch-res",
    () => @Concurrent.Outcome::Success(10),
    (_r, _exit) => {
      released.val = true
      Ok(())
    },
    r => @Stream.Channel::write(r).flat_map(_ => @Stream.Channel::write(r + 5)),
  )
  let via_stream = @Stream.Stream::from_channel(ch).run_collect()
  assert_eq(via_stream, @Concurrent.Outcome::Success([10, 15]))
  assert_true(released.val)

  // Channel::catch_all recovery
  let recovered : @Stream.Channel[Int32, Unit, String, Unit, Int32, Unit] = @Stream.Channel::fail(
    "boom",
  ).catch_all(_err => {
    @Stream.Channel::write(42).flat_map(_ => @Stream.Channel::succeed(99))
  })
  assert_eq(recovered.run_collect(), @Concurrent.Outcome::Success(([42], 99)))

  // Sink::to_channel & Sink::from_channel round-trip
  let sum_ch : @Stream.Channel[Unit, Int32, String, String, Int32, Unit] = @Stream.Sink::sum_int().to_channel()
  let out : @Concurrent.Outcome[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3, 4][:],
  ).run(@Stream.Sink::from_channel(sum_ch))
  assert_eq(out, @Concurrent.Outcome::Success(10))
}
