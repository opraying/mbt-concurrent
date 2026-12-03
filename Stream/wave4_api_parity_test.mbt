///|
test "Pull::is_done_failure and Pull::is_done_cause detect Done reasons accurately" {
  let done_reason : @Concurrent.Reason[@Stream.PullError[String, Int32]] = Fail(
    Done(42),
  )
  let err_reason : @Concurrent.Reason[@Stream.PullError[String, Int32]] = Fail(
    Error("boom"),
  )
  let die_reason : @Concurrent.Reason[@Stream.PullError[String, Int32]] = Die({
    message: "crash",
    location: "test",
  })
  let int_reason : @Concurrent.Reason[@Stream.PullError[String, Int32]] = Interrupt(
    UserRequested("stop"),
  )

  assert_true(@Stream.Pull::is_done_failure(done_reason))
  assert_false(@Stream.Pull::is_done_failure(err_reason))
  assert_false(@Stream.Pull::is_done_failure(die_reason))
  assert_false(@Stream.Pull::is_done_failure(int_reason))

  let done_cause = @Concurrent.Cause::fail(@Stream.PullError::Done(42))
  let err_cause : @Concurrent.Cause[@Stream.PullError[String, Int32]] = @Concurrent.Cause::fail(
    Error("boom"),
  )
  let mixed = err_cause.combine(done_cause)
  assert_true(@Stream.Pull::is_done_cause(done_cause))
  assert_false(@Stream.Pull::is_done_cause(err_cause))
  assert_true(@Stream.Pull::is_done_cause(mixed))
  let empty_cause : @Concurrent.Cause[@Stream.PullError[String, Int32]] = @Concurrent.Cause::empty()
  assert_false(@Stream.Pull::is_done_cause(empty_cause))
}

///|
test "Pull::filter_done matches Effect v4 semantics for pure, interrupt-merged, and failure-merged causes" {
  // Pure done succeeds
  let pure_done : @Concurrent.Cause[@Stream.PullError[String, String]] = @Concurrent.Cause::fail(
    Done("leftover"),
  )
  assert_eq(@Stream.Pull::filter_done(pure_done), Ok({ value: "leftover", }))

  // Done merged with Interrupt still succeeds
  let with_interrupt = @Concurrent.Cause::interrupt(UserRequested("cancel")).combine(
    pure_done,
  )
  assert_eq(
    @Stream.Pull::filter_done(with_interrupt),
    Ok({ value: "leftover", }),
  )

  // Done merged with Die strips Done and fails with Die
  let die_defect : @Concurrent.Defect = { message: "boom", location: "test", }
  let with_die = pure_done.combine(@Concurrent.Cause::die(die_defect))
  assert_eq(
    @Stream.Pull::filter_done(with_die),
    Err(@Concurrent.Cause::die(die_defect)),
  )

  // Done merged with ordinary error strips Done and fails with ordinary error
  let with_err = pure_done.combine(@Concurrent.Cause::fail(Error("io-err")))
  assert_eq(
    @Stream.Pull::filter_done(with_err),
    Err(@Concurrent.Cause::fail("io-err")),
  )

  // No Done present fails with original cause
  let no_done : @Concurrent.Cause[@Stream.PullError[String, String]] = @Concurrent.Cause::fail(
    Error("plain"),
  )
  assert_eq(
    @Stream.Pull::filter_done(no_done),
    Err(@Concurrent.Cause::fail("plain")),
  )
}

///|
test "Pull::filter_done_void, filter_no_done, filter_done_leftover, and done_exit_from_cause" {
  let void_done : @Concurrent.Cause[@Stream.PullError[String, Unit]] = @Concurrent.Cause::fail(
    Done(()),
  )
  assert_eq(@Stream.Pull::filter_done_void(void_done), Ok({ value: (), }))
  let void_mixed = void_done.combine(@Concurrent.Cause::fail(Error("bad")))
  assert_eq(
    @Stream.Pull::filter_done_void(void_mixed),
    Err(@Concurrent.Cause::fail("bad")),
  )

  // filter_no_done
  let only_err : @Concurrent.Cause[@Stream.PullError[String, Int32]] = @Concurrent.Cause::fail(
    Error("err"),
  )
  assert_eq(
    @Stream.Pull::filter_no_done(only_err),
    Ok(@Concurrent.Cause::fail("err")),
  )
  let has_done : @Concurrent.Cause[@Stream.PullError[String, Int32]] = @Concurrent.Cause::fail(
    Done(7),
  )
  assert_eq(@Stream.Pull::filter_no_done(has_done), Err(has_done))

  // filter_done_leftover
  assert_eq(@Stream.Pull::filter_done_leftover(has_done), Ok(7))
  assert_eq(
    @Stream.Pull::filter_done_leftover(only_err),
    Err(@Concurrent.Cause::fail("err")),
  )

  // done_exit_from_cause
  assert_eq(
    @Stream.Pull::done_exit_from_cause(has_done),
    @Concurrent.Exit::succeed(7),
  )
  let die_defect : @Concurrent.Defect = { message: "die", location: "test", }
  let done_plus_die = has_done.combine(@Concurrent.Cause::die(die_defect))
  assert_eq(
    @Stream.Pull::done_exit_from_cause(done_plus_die),
    @Concurrent.Exit::die(die_defect),
  )
}

///|
async test "Pull::catch_done recovers on clean End and preserves Halt failures" {
  // Primary emits [1, 2] then End; catch_done continues with [3, 4] then End.
  let stage : Ref[Int32] = { val: 0, }
  let primary : @Stream.Pull[Int32, String] = @Stream.Pull::new(() => {
    if stage.val == 0 {
      stage.val = 1
      Emit([1, 2])
    } else {
      End
    }
  })
  let recovered = primary.catch_done(() => {
    let emitted : Ref[Bool] = { val: false, }
    @Stream.Pull::new(() => {
      if emitted.val {
        End
      } else {
        emitted.val = true
        Emit([3, 4])
      }
    })
  })
  assert_eq(recovered.next(), @Stream.PullStep::Emit([1, 2]))
  assert_eq(recovered.next(), @Stream.PullStep::Emit([3, 4]))
  assert_eq(recovered.next(), @Stream.PullStep::End)

  // Primary halts with failure; on_done MUST NOT be called.
  let called : Ref[Bool] = { val: false, }
  let failing : @Stream.Pull[Int32, String] = @Stream.Pull::halt(
    @Concurrent.Cause::fail("upstream-err"),
  )
  let wrapped = failing.catch_done(() => {
    called.val = true
    @Stream.Pull::empty()
  })
  assert_eq(
    wrapped.next(),
    @Stream.PullStep::Halt(@Concurrent.Cause::fail("upstream-err")),
  )
  assert_false(called.val)
}

///|
async test "Channel upstream failure combinators encode, detect, unwrap, and restore failures" {
  // Typed Fail roundtrip with slot
  let slot : Ref[@Concurrent.Cause[String]?] = { val: None, }
  let src : @Stream.Pull[Int32, String] = @Stream.Pull::halt(
    @Concurrent.Cause::fail("db-down"),
  )
  let hidden : @Stream.Pull[Int32, Int32] = @Stream.Channel::upstream_failure_to_defect(
    src,
    slot~,
    render=e => e,
  )
  let hidden_cause = match hidden.next() {
    Halt(c) => c
    other => fail("expected Halt, got \{other}")
  }
  assert_true(@Stream.Channel::has_upstream_failure(hidden_cause))
  assert_false(
    @Stream.Channel::has_upstream_failure(@Concurrent.Cause::fail("ordinary")),
  )

  // Unwrap with slot recovers exact typed Cause[String]
  let raw_str_cause : @Concurrent.Cause[String] = @Concurrent.Cause::die(
    hidden_cause.find_die().unwrap(),
  )
  let restored = @Stream.Channel::unwrap_upstream_failure(raw_str_cause, slot~)
  assert_eq(restored, @Concurrent.Cause::fail("db-down"))
  assert_false(@Stream.Channel::has_upstream_failure(restored))

  // Without slot, Die/Interrupt causes roundtrip losslessly
  let orig_interrupt : @Concurrent.Cause[String] = @Concurrent.Cause::interrupt(
    UserRequested("abort"),
  )
  let hidden_int : @Stream.Pull[Int32, Int32] = @Stream.Channel::upstream_failure_to_defect(
    @Stream.Pull::halt(orig_interrupt),
  )
  let hidden_int_cause = match hidden_int.next() {
    Halt(c) => c
    other => fail("expected Halt, got \{other}")
  }
  assert_true(@Stream.Channel::has_upstream_failure(hidden_int_cause))
  let unwrapped_int = @Stream.Channel::unwrap_upstream_failure(hidden_int_cause)
  assert_eq(unwrapped_int, @Concurrent.Cause::interrupt(UserRequested("abort")))
  assert_false(@Stream.Channel::has_upstream_failure(unwrapped_int))

  // restore_upstream_failure unwraps outcome cause and preserves Success
  let ok_res : @Concurrent.Outcome[Int32, String] = @Stream.Channel::restore_upstream_failure(() => {
      @Concurrent.Outcome::Success(99)
    },
  )
  assert_eq(ok_res, @Concurrent.Outcome::Success(99))

  let fail_res : @Concurrent.Outcome[Int32, String] = @Stream.Channel::restore_upstream_failure(
    () => @Concurrent.Outcome::from_cause(raw_str_cause),
    slot~,
  )
  assert_eq(fail_res, @Concurrent.Outcome::Failure("db-down"))
}

///|
async test "Channel::context_with, provide_context, provide_service, update_context, and update_service" {
  let prefix_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("prefix")
  let mult_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("mult")

  let base : @Stream.Channel[String, Unit, String, Unit, Unit, Unit] = @Stream.Channel::context_with(ctx => {
      let p = ctx.get_or_else(prefix_tag, () => "none")
      let m = ctx.get_or_else(mult_tag, () => 1)
      @Stream.Channel::write("\{p}:\{m}")
    },
  )

  // provide_context merges both services
  let ctx = @Layer.Context::make(prefix_tag, "hi").add(mult_tag, 3)
  assert_eq(
    base.provide_context(ctx).run_collect(),
    @Concurrent.Outcome::Success((["hi:3"], ())),
  )

  // provide_service + update_service
  let updated = base
    .update_service(mult_tag, n => n * 10)
    .provide_service(prefix_tag, "svc")
    .provide_service(mult_tag, 4)
  assert_eq(
    updated.run_collect(),
    @Concurrent.Outcome::Success((["svc:40"], ())),
  )

  // update_context transforms entire context
  let transformed = base
    .update_context(c => c.add(prefix_tag, "overridden"))
    .provide_service(prefix_tag, "orig")
    .provide_service(mult_tag, 2)
  assert_eq(
    transformed.run_collect(),
    @Concurrent.Outcome::Success((["overridden:2"], ())),
  )
}

///|
async test "Channel::provide_service_effect acquires asynchronously and propagates failure" {
  let key_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("api_key")
  let ch : @Stream.Channel[String, Unit, String, Unit, Unit, Unit] = @Stream.Channel::context_with(ctx => {
      @Stream.Channel::write(ctx.get_or_else(key_tag, () => "missing"))
    },
  )

  let ok_ch = ch.provide_service_effect(key_tag, () => {
    @Concurrent.Outcome::Success("secret-123")
  })
  assert_eq(
    ok_ch.run_collect(),
    @Concurrent.Outcome::Success((["secret-123"], ())),
  )

  let fail_ch = ch.provide_service_effect(key_tag, () => {
    @Concurrent.Outcome::Failure("auth-failed")
  })
  assert_eq(fail_ch.run_collect(), @Concurrent.Outcome::Failure("auth-failed"))
}

///|
async test "Channel::provide builds scoped Layer, runs finalizers, and honors local_ flag" {
  let db_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("db")
  let events : Array[String] = []
  let scoped_layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    db_tag,
    _ctx => {
      events.push("acquire")
      @Concurrent.Outcome::Success("pg-conn")
    },
    (conn, _status) => {
      events.push("release:" + conn)
      Ok(())
    },
  )

  let ch : @Stream.Channel[String, Unit, String, Unit, Unit, Unit] = @Stream.Channel::context_with(ctx => {
      @Stream.Channel::write(ctx.get_or_else(db_tag, () => "none"))
    },
  )

  assert_eq(
    ch.provide(scoped_layer).run_collect(),
    @Concurrent.Outcome::Success((["pg-conn"], ())),
  )
  assert_eq(events, ["acquire", "release:pg-conn"])

  // local_=true builds fresh instance cleanly
  assert_eq(
    ch.provide(scoped_layer, local_=true).run_collect(),
    @Concurrent.Outcome::Success((["pg-conn"], ())),
  )
  assert_eq(events, ["acquire", "release:pg-conn", "acquire", "release:pg-conn"])

  // Failing layer halts channel with layer error
  let bad_layer : @Layer.Layer[String] = @Layer.Layer::fail("layer-boom")
  assert_eq(
    ch.provide(bad_layer).run_collect(),
    @Concurrent.Outcome::Failure("layer-boom"),
  )
}

///|
async test "Channel::mk_uint8_array concatenates byte chunks and propagates failure" {
  let ch : @Stream.Channel[Bytes, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [b"\x01\x02", b"\x03", b"\x04\x05"][:],
  )
  assert_eq(
    ch.mk_uint8_array(),
    @Concurrent.Outcome::Success(b"\x01\x02\x03\x04\x05"),
  )

  let empty_ch : @Stream.Channel[Bytes, Unit, String, Unit, Unit, Unit] = @Stream.Channel::empty()
  assert_eq(empty_ch.mk_uint8_array(), @Concurrent.Outcome::Success(b""))

  let failing_ch : @Stream.Channel[Bytes, Unit, String, Unit, Unit, Unit] = @Stream.Channel::write(
    b"\x01",
  ).concat(@Stream.Channel::fail("read-err"))
  assert_eq(
    failing_ch.mk_uint8_array(),
    @Concurrent.Outcome::Failure("read-err"),
  )
}

///|
async test "Sink::provide_context and Sink::provide_service supply services during consumption" {
  let factor_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("factor")
  let offset_tag : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("offset")

  // Sink reading service through Channel::context_with -> Channel::to_sink
  let sink_from_ch : @Stream.Sink[Int32, Int32, String] = @Stream.Channel::context_with(ctx => {
      let factor = ctx.get_or_else(factor_tag, () => 1)
      let offset = ctx.get_or_else(offset_tag, () => 0)
      @Stream.Sink::reduce(() => offset, (acc, x) => acc + x * factor).to_channel()
    },
  ).to_sink()

  let src : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3][:],
  )
  assert_eq(
    src.run(sink_from_ch.provide_service(factor_tag, 10)),
    @Concurrent.Outcome::Success(60),
  )

  let ctx = @Layer.Context::make(factor_tag, 2).add(offset_tag, 100)
  assert_eq(
    src.run(sink_from_ch.provide_context(ctx)),
    @Concurrent.Outcome::Success(112),
  )
}

///|
async test "Stream::service and Stream::service_option resolve services across map and flat_map" {
  let greeter_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new(
    "greeter",
  )

  // service_option - none
  let opt_none : @Stream.Stream[String?, String] = @Stream.Stream::service_option(
    greeter_tag,
  )
  assert_eq(opt_none.run_collect(), @Concurrent.Outcome::Success([None]))

  // service_option - some, transformed via map
  let opt_some : @Stream.Stream[String?, String] = @Stream.Stream::service_option(
      greeter_tag,
    )
    .map(opt => opt.map(g => "\{g}, World!"))
    .provide_service(greeter_tag, "Hello")
  assert_eq(
    opt_some.run_collect(),
    @Concurrent.Outcome::Success([Some("Hello, World!")]),
  )

  // service - present across flat_map
  let svc_stream : @Stream.Stream[String, String] = @Stream.Stream::from_view(
      ["A", "B"][:],
    )
    .flat_map(label => {
      @Stream.Stream::service(greeter_tag).map(g => "\{g}:\{label}")
    })
    .provide_service(greeter_tag, "Hi")
  assert_eq(
    svc_stream.run_collect(),
    @Concurrent.Outcome::Success(["Hi:A", "Hi:B"]),
  )

  // service - missing halts with Defect
  let missing : @Stream.Stream[String, String] = @Stream.Stream::service(
    greeter_tag,
  )
  match missing.run_collect() {
    Defect(d) => assert_true(d.message.contains("greeter"))
    other => fail("expected Defect for missing service, got \{other}")
  }
}

///|
async test "Stream::provide_context, provide_service_effect, update_context, and update_service" {
  let tag_a : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("a")
  let tag_b : @Layer.ServiceTag[Int32] = @Layer.ServiceTag::new("b")

  let sum_services : @Stream.Stream[Int32, String] = @Stream.Stream::service(
    tag_a,
  ).flat_map(a => @Stream.Stream::service(tag_b).map(b => a + b))

  // provide_context
  let ctx = @Layer.Context::make(tag_a, 10).add(tag_b, 20)
  assert_eq(
    sum_services.provide_context(ctx).run_collect(),
    @Concurrent.Outcome::Success([30]),
  )

  // provide_service_effect success + failure
  let eff_ok = sum_services
    .provide_service_effect(tag_a, () => @Concurrent.Outcome::Success(7))
    .provide_service(tag_b, 8)
  assert_eq(eff_ok.run_collect(), @Concurrent.Outcome::Success([15]))

  let eff_fail = sum_services
    .provide_service_effect(tag_a, () => @Concurrent.Outcome::Failure("no-a"))
    .provide_service(tag_b, 8)
  assert_eq(eff_fail.run_collect(), @Concurrent.Outcome::Failure("no-a"))

  // update_service & update_context
  let upd = sum_services
    .update_service(tag_a, x => x * 5)
    .update_context(c => c.add(tag_b, 99))
    .provide_service(tag_a, 4)
    .provide_service(tag_b, 1)
  assert_eq(upd.run_collect(), @Concurrent.Outcome::Success([119]))
}

///|
async test "Stream::provide builds scoped Layer and runs finalizer on normal and early termination" {
  let conn_tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("conn")
  let log : Array[String] = []
  let layer : @Layer.Layer[String] = @Layer.Layer::scoped(
    conn_tag,
    _ctx => {
      log.push("open")
      @Concurrent.Outcome::Success("live")
    },
    (c, _exit) => {
      log.push("close:" + c)
      Ok(())
    },
  )

  let stream : @Stream.Stream[String, String] = @Stream.Stream::service(
    conn_tag,
  ).flat_map(c => @Stream.Stream::from_view(["\{c}:1", "\{c}:2", "\{c}:3"][:]))

  // Early take(1) still closes scoped layer
  assert_eq(
    stream.provide(layer).take(1).run_collect(),
    @Concurrent.Outcome::Success(["live:1"]),
  )
  assert_eq(log, ["open", "close:live"])

  // Failing layer halts stream
  let bad : @Layer.Layer[String] = @Layer.Layer::fail("init-failed")
  assert_eq(
    stream.provide(bad).run_collect(),
    @Concurrent.Outcome::Failure("init-failed"),
  )
}

///|
async test "Stream::zip_flatten flattens pairs with right stream and handles length/error edge cases" {
  let pairs : @Stream.Stream[(Int32, String), String] = @Stream.Stream::from_view(
    [(1, "a"), (2, "b"), (3, "c")][:],
  )
  let right : @Stream.Stream[String, String] = @Stream.Stream::from_view(
    ["x", "y", "z"][:],
  )
  assert_eq(
    pairs.zip_flatten(right).run_collect(),
    @Concurrent.Outcome::Success([(1, "a", "x"), (2, "b", "y"), (3, "c", "z")]),
  )

  // Shorter right terminates early
  let short_right : @Stream.Stream[String, String] = @Stream.Stream::from_view(
    ["x"][:],
  )
  assert_eq(
    pairs.zip_flatten(short_right).run_collect(),
    @Concurrent.Outcome::Success([(1, "a", "x")]),
  )

  // Empty left produces empty
  let empty_left : @Stream.Stream[(Int32, String), String] = @Stream.Stream::empty()
  assert_eq(
    empty_left.zip_flatten(right).run_collect(),
    @Concurrent.Outcome::Success([]),
  )

  // Failure on right propagates
  let failing_right : @Stream.Stream[String, String] = @Stream.Stream::from_view(
    ["x"][:],
  ).concat(@Stream.Stream::fail("ouch"))
  assert_eq(
    pairs.zip_flatten(failing_right).run_collect(),
    @Concurrent.Outcome::Failure("ouch"),
  )
}

///|
async test "Stream::mk_array_buffer concatenates byte chunks into FixedArray[Byte]" {
  let s : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
    [b"\x01\x02", b"\x03\x04\x05"][:],
  )
  match s.mk_array_buffer() {
    Success(buf) => {
      assert_eq(buf.length(), 5)
      assert_eq(buf[0], b'\x01')
      assert_eq(buf[1], b'\x02')
      assert_eq(buf[2], b'\x03')
      assert_eq(buf[3], b'\x04')
      assert_eq(buf[4], b'\x05')
      // Verify mutable FixedArray[Byte]
      buf[0] = b'\xff'
      assert_eq(buf[0], b'\xff')
    }
    other => fail("expected Success, got \{other}")
  }

  let empty_s : @Stream.Stream[Bytes, String] = @Stream.Stream::empty()
  match empty_s.mk_array_buffer() {
    Success(buf) => assert_eq(buf.length(), 0)
    other => fail("expected empty Success, got \{other}")
  }

  let bad_s : @Stream.Stream[Bytes, String] = @Stream.Stream::succeed(b"\x01").concat(
    @Stream.Stream::fail("eof"),
  )
  assert_eq(bad_s.mk_array_buffer(), @Concurrent.Outcome::Failure("eof"))
}

///|
async test "Stream and Sink context scopes isolate nested service bindings cleanly" {
  let tag : @Layer.ServiceTag[String] = @Layer.ServiceTag::new("env")
  let memo = @Layer.MemoMap::new()
  let builds : Ref[Int32] = { val: 0, }
  let shared_layer : @Layer.Layer[String] = @Layer.Layer::from_async(tag, _ctx => {
    builds.val = builds.val + 1
    @Concurrent.Outcome::Success("shared-\{builds.val}")
  })

  let s1 : @Stream.Stream[String, String] = @Stream.Stream::service(tag).provide(
    shared_layer,
    memo~,
  )
  assert_eq(s1.run_collect(), @Concurrent.Outcome::Success(["shared-1"]))

  // After stream finishes, ambient context is restored to empty (no leakage)
  let after_opt : @Stream.Stream[String?, String] = @Stream.Stream::service_option(
    tag,
  )
  assert_eq(after_opt.run_collect(), @Concurrent.Outcome::Success([None]))

  // Sink::provide_service does not leak into stream's own provide_service scope
  let sink : @Stream.Sink[String, String, String] = @Stream.Channel::context_with(ctx => {
      let sink_env = ctx.get_or_else(tag, () => "none")
      @Stream.Sink::reduce(() => sink_env, (acc, x) => acc + "|" + x).to_channel()
    },
  ).to_sink()
  let combined = @Stream.Stream::service(tag)
    .provide_service(tag, "from-stream")
    .run(sink.provide_service(tag, "from-sink"))
  assert_eq(combined, @Concurrent.Outcome::Success("from-sink|from-stream"))
}
