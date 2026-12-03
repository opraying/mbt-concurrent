///|
async test "ChannelSchema: encode, encode_unknown, decode, decode_unknown, and error accumulation" {
  let int_schema : @Schema.Schema[Int32] = @Schema.Schema::int().check(
    @Schema.is_positive(),
  )

  // Encode valid chunk
  let src_ints : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [1, 2, 3][:],
  )
  let encoded_ch = src_ints.pipe_to(@Stream.ChannelSchema::encode(int_schema))
  match encoded_ch.run_collect() {
    Success((items, _)) =>
      assert_eq(items, [
        @json.Json::number(1.0),
        @json.Json::number(2.0),
        @json.Json::number(3.0),
      ])
    other => fail("expected encoded success, got \{other}")
  }

  // Decode valid chunk via decode_unknown
  let raw_json : Array[@json.Json] = [
    @json.Json::number(10.0),
    @json.Json::number(20.0),
  ]
  let src_json : @Stream.Channel[@json.Json, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    raw_json[:],
  )
  let decoded_ch = src_json.pipe_to(
    @Stream.ChannelSchema::decode_unknown(int_schema),
  )
  match decoded_ch.run_collect() {
    Success((items, _)) => assert_eq(items, [10, 20])
    other => fail("expected decoded success, got \{other}")
  }

  // Error accumulation with errors=All vs errors=First
  let bad_json : Array[@json.Json] = [
    @json.Json::number(-1.0),
    @json.Json::number(5.0),
    @json.Json::string("oops"),
  ]
  let src_bad : @Stream.Channel[@json.Json, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    bad_json[:],
  )
  let acc_ch = src_bad.pipe_to(
    @Stream.ChannelSchema::decode(int_schema, errors=All),
  )
  match acc_ch.run_collect() {
    Failure(err) => {
      assert_true(err.is_schema())
      assert_false(err.is_upstream())
      match err.issue() {
        Some(issue) => assert_eq(issue.flatten().length(), 2)
        None => fail("expected schema issue")
      }
    }
    other => fail("expected accumulated schema failure, got \{other}")
  }

  let first_ch = src_bad.pipe_to(
    @Stream.ChannelSchema::decode(int_schema, errors=First),
  )
  match first_ch.run_collect() {
    Failure(err) =>
      match err.issue() {
        Some(issue) => assert_eq(issue.flatten().length(), 1)
        None => fail("expected first schema issue")
      }
    other => fail("expected first schema failure, got \{other}")
  }

  // Upstream failure preserved as ChannelSchemaError::Upstream
  let up_fail : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::fail(
    "boom",
  )
  let up_res = up_fail
    .pipe_to(@Stream.ChannelSchema::encode_unknown(int_schema))
    .run_collect()
  match up_res {
    Failure(err) => {
      assert_true(err.is_upstream())
      assert_eq(err.upstream_error(), Some("boom"))
    }
    other => fail("expected upstream failure, got \{other}")
  }
}

///|
async test "ChannelSchema: duplex, duplex_unknown, and Stream encode_schema/decode_schema" {
  let req_schema : @Schema.Schema[Int32] = @Schema.Schema::int()
  let resp_schema : @Schema.Schema[String] = @Schema.Schema::string()

  let wire : @Stream.Channel[
    @json.Json,
    @json.Json,
    String,
    @Stream.ChannelSchemaError[Unit],
    Unit,
    Unit,
  ] = @Stream.Channel::from_pull((_scope, _group, input) => {
    async fn() -> @Stream.ChannelStep[@json.Json, String, Unit] noraise {
      match input.next() {
        Emit(chunk) => {
          let out : Array[@json.Json] = []
          for j in chunk {
            match j {
              Number(n, ..) =>
                out.push(@json.Json::string("v=\{n.to_int() * 2}"))
              _ => return Halt(@Concurrent.Cause::fail("expected number"))
            }
          }
          Emit(out)
        }
        Done(d) => Done(d)
        Halt(c) =>
          Halt(
            c.map_error(e => {
              match e {
                Upstream(_) => "upstream"
                Schema(issue) => issue.format()
              }
            }),
          )
      }
    }
  })

  let duplex_ch = @Stream.ChannelSchema::duplex(
    wire,
    input_schema=req_schema,
    output_schema=resp_schema,
  )
  let in1 : @Stream.Channel[Int32, Unit, Unit, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [3, 7][:],
  )
  let res = in1.pipe_to(duplex_ch).run_collect()
  assert_eq(res, @Concurrent.Outcome::Success((["v=6", "v=14"], ())))

  let duplex_unk = @Stream.ChannelSchema::duplex_unknown(
    wire,
    input_schema=req_schema,
    output_schema=resp_schema,
  )
  let in2 : @Stream.Channel[Int32, Unit, Unit, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [5][:],
  )
  let res2 = in2.pipe_to(duplex_unk).run_collect()
  assert_eq(res2, @Concurrent.Outcome::Success((["v=10"], ())))

  // Stream::encode_schema and Stream::decode_schema round-trip + error mapping
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3][:],
  )
  let roundtrip = s
    .encode_schema(req_schema, on_error=i => i.format())
    .decode_schema(req_schema, on_error=i => i.format())
    .run_collect()
  assert_eq(roundtrip, @Concurrent.Outcome::Success([1, 2, 3]))

  let bad_stream : @Stream.Stream[@json.Json, String] = @Stream.Stream::from_view(
    [@json.Json::string("not-an-int")][:],
  )
  match
    bad_stream
    .decode_schema(req_schema, on_error=i => "schema:\{i.format()}")
    .run_collect() {
    Failure(msg) => assert_true(msg.has_prefix("schema:"))
    other => fail("expected mapped schema failure, got \{other}")
  }
}

///|
async test "Stream compression codecs: gzip, deflate, and zlib streaming round-trips and error handling" {
  let sb = StringBuilder()
  for i in 0..<400 {
    sb.write_string("line-\{i}: the quick brown fox jumps over the lazy dog!\n")
  }
  let full_bytes = @utf8.encode(sb.to_string())
  let chunks : Array[Bytes] = []
  let mut off : Int32 = 0
  let step : Int32 = 137
  while off < full_bytes.length() {
    let end_off = if off + step < full_bytes.length() {
      off + step
    } else {
      full_bytes.length()
    }
    let slice_arr : FixedArray[Byte] = FixedArray::make(end_off - off, b'\x00')
    for i in 0..<(end_off - off) {
      slice_arr[i] = full_bytes[off + i]
    }
    chunks.push(Bytes::from_array(slice_arr))
    off = end_off
  }

  // 1. Gzip round-trip with small codec buffer_size
  let gz_src : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
    chunks[:],
    chunk_size=3,
  )
  let gz_compressed = gz_src.compress_gzip(buffer_size=512).mk_bytes()
  let gz_bytes = match gz_compressed {
    Success(b) => b
    other => fail("gzip compress failed: \{other}")
  }
  assert_true(gz_bytes.length() < full_bytes.length())

  let gz_pieces : Array[Bytes] = []
  let mut gp : Int32 = 0
  while gp < gz_bytes.length() {
    let ge = if gp + 13 < gz_bytes.length() {
      gp + 13
    } else {
      gz_bytes.length()
    }
    let arr : FixedArray[Byte] = FixedArray::make(ge - gp, b'\x00')
    for i in 0..<(ge - gp) {
      arr[i] = gz_bytes[gp + i]
    }
    gz_pieces.push(Bytes::from_array(arr))
    gp = ge
  }
  let gz_in : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
    gz_pieces[:],
    chunk_size=2,
  )
  let gz_out = gz_in
    .decompress_gzip(on_invalid=m => m, buffer_size=512)
    .mk_bytes()
  assert_eq(gz_out, @Concurrent.Outcome::Success(full_bytes))

  // Empty stream gzip round-trip
  let gz_empty : @Stream.Stream[Bytes, String] = @Stream.Stream::empty()
  let gz_empty_rt = gz_empty
    .compress_gzip()
    .decompress_gzip(on_invalid=m => m)
    .mk_bytes()
  assert_eq(gz_empty_rt, @Concurrent.Outcome::Success(b""))

  // Multi-member concatenated gzip
  let p1_src : @Stream.Stream[Bytes, String] = @Stream.Stream::succeed(
    @utf8.encode("hello "),
  )
  let part1 = match p1_src.compress_gzip().mk_bytes() {
    Success(b) => b
    other => fail("part1 failed: \{other}")
  }
  let p2_src : @Stream.Stream[Bytes, String] = @Stream.Stream::succeed(
    @utf8.encode("world"),
  )
  let part2 = match p2_src.compress_gzip().mk_bytes() {
    Success(b) => b
    other => fail("part2 failed: \{other}")
  }
  let multi_src : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
    [part1, part2][:],
  )
  let multi_gz = multi_src.decompress_gzip(on_invalid=m => m).mk_bytes()
  assert_eq(multi_gz, @Concurrent.Outcome::Success(@utf8.encode("hello world")))

  // Corrupt gzip fails cleanly
  let bad_gz : @Stream.Stream[Bytes, String] = @Stream.Stream::succeed(
    b"\x00\x01\x02\x03",
  )
  match bad_gz.decompress_gzip(on_invalid=m => m).mk_bytes() {
    Failure(msg) => assert_true(msg.contains("gzip"))
    other => fail("expected gzip error, got \{other}")
  }

  // 2. Deflate round-trip + empty + corrupt error
  let flate_src : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
    chunks[:],
    chunk_size=5,
  )
  let flate_rt = flate_src
    .compress_deflate(buffer_size=512)
    .decompress_deflate(on_invalid=m => m, buffer_size=512)
    .mk_bytes()
  assert_eq(flate_rt, @Concurrent.Outcome::Success(full_bytes))

  let flate_empty : @Stream.Stream[Bytes, String] = @Stream.Stream::empty()
  assert_eq(
    flate_empty
    .compress_deflate()
    .decompress_deflate(on_invalid=m => m)
    .mk_bytes(),
    @Concurrent.Outcome::Success(b""),
  )

  let bad_flate : @Stream.Stream[Bytes, String] = @Stream.Stream::succeed(
    b"\xFF\xFF",
  )
  match bad_flate.decompress_deflate(on_invalid=m => m).mk_bytes() {
    Failure(msg) => assert_true(msg.contains("deflate"))
    other => fail("expected deflate error, got \{other}")
  }

  // 3. Zlib round-trip + empty + corrupt error
  let zlib_src : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
    chunks[:],
    chunk_size=4,
  )
  let zlib_rt = zlib_src
    .compress_zlib(buffer_size=512)
    .decompress_zlib(on_invalid=m => m, buffer_size=512)
    .mk_bytes()
  assert_eq(zlib_rt, @Concurrent.Outcome::Success(full_bytes))

  let zlib_empty : @Stream.Stream[Bytes, String] = @Stream.Stream::empty()
  assert_eq(
    zlib_empty.compress_zlib().decompress_zlib(on_invalid=m => m).mk_bytes(),
    @Concurrent.Outcome::Success(b""),
  )

  let bad_zlib : @Stream.Stream[Bytes, String] = @Stream.Stream::succeed(
    b"\x78\x9C\x00",
  )
  match bad_zlib.decompress_zlib(on_invalid=m => m).mk_bytes() {
    Failure(msg) => assert_true(msg.contains("zlib"))
    other => fail("expected zlib error, got \{other}")
  }
}

///|
async test "Channel v4: transforms, identity, acquire_release, constructors, and bracketed cleanup" {
  // identity
  let id_src : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [1, 2, 3][:],
  )
  let id_res = id_src.pipe_to(@Stream.Channel::identity()).run_collect()
  assert_eq(id_res, @Concurrent.Outcome::Success(([1, 2, 3], ())))

  // from_transform_bracket closes forked scope immediately on Done
  let bracket_closed : Ref[Bool] = { val: false, }
  let bracket_ch : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_transform_bracket((
      _input,
      _scope,
      forked,
      _group,
    ) => {
      ignore(
        forked.add_finalizer_or_run("bracket", _exit => {
          bracket_closed.val = true
          Ok(())
        }),
      )
      let sent : Ref[Bool] = { val: false, }
      @Concurrent.Outcome::Success(() => {
        if sent.val {
          Done(())
        } else {
          sent.val = true
          Emit([99])
        }
      })
    },
  )
  assert_eq(bracket_ch.run_collect(), @Concurrent.Outcome::Success(([99], ())))
  assert_true(bracket_closed.val)

  // transform_pull + to_transform
  let base_ch : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [2, 4][:],
  )
  let doubled = base_ch.transform_pull((up, _scope, _group) => {
    @Concurrent.Outcome::Success(async fn() -> @Stream.ChannelStep[
      Int32,
      String,
      Unit,
    ] noraise {
      match up() {
        Emit(chunk) => Emit(chunk.map(x => x * 3))
        Done(d) => Done(d)
        Halt(c) => Halt(c)
      }
    })
  })
  let _ = doubled.to_transform()
  assert_eq(doubled.run_collect(), @Concurrent.Outcome::Success(([6, 12], ())))

  // acquire_release releases resource cleanly
  let released : Array[String] = []
  let acq_ch : @Stream.Channel[String, Unit, String, Unit, Unit, Unit] = @Stream.Channel::acquire_release(
    () => @Concurrent.Outcome::Success("handle-1"),
    (r, _exit) => {
      released.push(r)
      Ok(())
    },
  )
  assert_eq(
    acq_ch.run_collect(),
    @Concurrent.Outcome::Success((["handle-1"], ())),
  )
  assert_eq(released, ["handle-1"])

  // Constructors
  let c_end : @Stream.Channel[Int32, Unit, String, Unit, String, Unit] = @Stream.Channel::end(
    "done",
  )
  assert_eq(
    c_end.run_collect(),
    @Concurrent.Outcome::Success((([] : Array[Int32]), "done")),
  )
  let c_end_sync : @Stream.Channel[Int32, Unit, String, Unit, Int32, Unit] = @Stream.Channel::end_sync(() => {
      42
    },
  )
  assert_eq(
    c_end_sync.run_collect(),
    @Concurrent.Outcome::Success((([] : Array[Int32]), 42)),
  )
  let c_sync : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::sync(() => {
      7
    },
  )
  assert_eq(c_sync.run_collect(), @Concurrent.Outcome::Success(([7], ())))
  let fail_s : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::fail_sync(() => {
      "lazy-err"
    },
  )
  assert_eq(fail_s.run_collect(), @Concurrent.Outcome::Failure("lazy-err"))
  let fail_cs : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::fail_cause_sync(() => {
      @Concurrent.Cause::fail("cause-err")
    },
  )
  assert_eq(fail_cs.run_collect(), @Concurrent.Outcome::Failure("cause-err"))
  let die_ch : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::die(
    "fatal",
  )
  assert_true(die_ch.run_collect().is_defect())

  let chunk_val = @Data.Chunk::from_view([10, 20, 30][:])
  let c_chunk : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_chunk(
    chunk_val,
  )
  assert_eq(
    c_chunk.run_collect(),
    @Concurrent.Outcome::Success(([10, 20, 30], ())),
  )
  let c_iter : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_iterator(
    () => [1, 2, 3].iter(),
    chunk_size=2,
  )
  assert_eq(c_iter.run_collect(), @Concurrent.Outcome::Success(([1, 2, 3], ())))
  let c_iter_arr : @Stream.Channel[Array[Int32], Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_iterator_array(
    () => [1, 2, 3].iter(),
    chunk_size=2,
  )
  assert_eq(
    c_iter_arr.run_collect(),
    @Concurrent.Outcome::Success(([[1, 2], [3]], ())),
  )
  let c_async : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_async(() => {
      @Concurrent.Outcome::Success(55)
    },
  )
  assert_eq(c_async.run_collect(), @Concurrent.Outcome::Success(([55], ())))
  let c_async_done : @Stream.Channel[Int32, Unit, String, Unit, String, Unit] = @Stream.Channel::from_async_done(() => {
      @Concurrent.Outcome::Success("ok")
    },
  )
  assert_eq(
    c_async_done.run_collect(),
    @Concurrent.Outcome::Success((([] : Array[Int32]), "ok")),
  )
  let drained_flag : Ref[Bool] = { val: false, }
  let c_drain : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_async_drain(() => {
      drained_flag.val = true
      @Concurrent.Outcome::Success(123)
    },
  )
  assert_eq(
    c_drain.run_collect(),
    @Concurrent.Outcome::Success((([] : Array[Int32]), ())),
  )
  assert_true(drained_flag.val)
  let c_take : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_async_take(() => {
      @Concurrent.Outcome::Success(@Stream.Take::chunk([4, 5][:]))
    },
  )
  assert_eq(c_take.run_collect(), @Concurrent.Outcome::Success(([4, 5], ())))

  // embed_input
  let seen_in : Array[Int32] = []
  let inner_emb : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [100, 200][:],
  )
  let embedded : @Stream.Channel[Int32, Int32, String, String, Unit, Unit] = inner_emb.embed_input(up => {
      for ;; {
        match up.next() {
          Emit(chunk) =>
            for x in chunk {
              seen_in.push(x)
            }
          Done(_) | Halt(_) => break
        }
      }
    },
  )
  let up_emb : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [1, 2][:],
  )
  let emb_res = up_emb.pipe_to(embedded).run_collect()
  assert_eq(emb_res, @Concurrent.Outcome::Success(([100, 200], ())))
}

///|
async test "Channel v4: filtering, mapping, error recovery, text codecs, queues, pubsub, and runners" {
  let tapped : Array[Int32] = []
  let src5 : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [1, 2, 3, 4, 5][:],
  )
  let pipeline = src5
    .filter(x => x % 2 == 1)
    .tap(x => tapped.push(x))
    .map_async(x => @Concurrent.Outcome::Success(x * 10))
    .filter_map(x => if x > 10 { Some(x + 1) } else { None })
  assert_eq(
    pipeline.run_collect(),
    @Concurrent.Outcome::Success(([31, 51], ())),
  )
  assert_eq(tapped, [1, 3, 5])

  // filter_array, filter_map_array, filter_array_async, filter_map_array_async
  let arr_src : @Stream.Channel[Array[Int32], Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_iterator_array(
    () => [1, 2, 3, 4].iter(),
    chunk_size=2,
  )
  let arr_ch = arr_src
    .filter_array(x => x % 2 == 0)
    .filter_map_array(x => Some(x * 5))
  assert_eq(
    arr_ch.run_collect(),
    @Concurrent.Outcome::Success(([[10], [20]], ())),
  )

  let arr_async_ch = arr_src
    .filter_array_async(x => @Concurrent.Outcome::Success(x > 1))
    .filter_map_array_async(x => @Concurrent.Outcome::Success(Some(x + 10)))
  assert_eq(
    arr_async_ch.run_collect(),
    @Concurrent.Outcome::Success(([[12], [13, 14]], ())),
  )

  // map_accum, scan, scan_async, concat, concat_with, or_else_if_empty, flatten_array, flatten_take, drain
  let src3 : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [1, 2, 3][:],
  )
  assert_eq(
    src3.map_accum(0, (s, x) => (s + x, s + x)).run_collect(),
    @Concurrent.Outcome::Success(([1, 3, 6], ())),
  )

  let src2 : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [1, 2][:],
  )
  assert_eq(
    src2.scan(0, (s, x) => s + x).run_collect(),
    @Concurrent.Outcome::Success(([0, 1, 3], ())),
  )
  assert_eq(
    src2
    .scan_async(10, (s, x) => @Concurrent.Outcome::Success(s + x))
    .run_collect(),
    @Concurrent.Outcome::Success(([10, 11, 13], ())),
  )
  let w1 : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::write(
    1,
  )
  assert_eq(
    w1
    .concat(@Stream.Channel::write(2))
    .concat_with(_ => @Stream.Channel::end("fin"))
    .run_collect(),
    @Concurrent.Outcome::Success(([1, 2], "fin")),
  )
  let emp : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::empty()
  assert_eq(
    emp.or_else_if_empty(() => @Stream.Channel::write(9)).run_collect(),
    @Concurrent.Outcome::Success(([9], ())),
  )
  let nested : @Stream.Channel[Array[Int32], Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [[1, 2], [3]][:],
  )
  assert_eq(
    nested.flatten_array().run_collect(),
    @Concurrent.Outcome::Success(([1, 2, 3], ())),
  )
  let takes : Array[@Stream.Take[Int32, String]] = [
    @Stream.Take::chunk([7, 8][:]),
    @Stream.Take::end(),
  ]
  let take_src : @Stream.Channel[
    @Stream.Take[Int32, String],
    Unit,
    String,
    Unit,
    Unit,
    Unit,
  ] = @Stream.Channel::from_array(takes[:])
  assert_eq(
    take_src.flatten_take().run_collect(),
    @Concurrent.Outcome::Success(([7, 8], ())),
  )
  let drained_ch : @Stream.Channel[String, Unit, String, Unit, Int32, Unit] = w1
    .flat_map(_ => @Stream.Channel::end(42))
    .drain()
  assert_eq(drained_ch.run_collect(), @Concurrent.Outcome::Success(([], 42)))

  // Error recovery: catch_cause, catch_defect, catch_if, retry
  let seen_err : Ref[String] = { val: "", }
  let fail_e1 : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::fail(
    "e1",
  )
  let rec = fail_e1
    .tap_error(e => seen_err.val = e)
    .catch_if(e => e == "e1", _ => @Stream.Channel::write(88))
  assert_eq(rec.run_collect(), @Concurrent.Outcome::Success(([88], ())))
  assert_eq(seen_err.val, "e1")

  let die_boom : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::die(
    "boom",
  )
  let defect_rec = die_boom.catch_defect(_ => @Stream.Channel::write(77))
  assert_eq(defect_rec.run_collect(), @Concurrent.Outcome::Success(([77], ())))

  let attempts : Ref[Int32] = { val: 0, }
  let flaky : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::suspend(() => {
      attempts.val = attempts.val + 1
      if attempts.val < 3 {
        @Stream.Channel::fail("try-again")
      } else {
        @Stream.Channel::write(attempts.val)
      }
    },
  )
  let retried = flaky.retry(@Schedule.StepSchedule::recurs(4))
  assert_eq(retried.run_collect(), @Concurrent.Outcome::Success(([3], ())))

  // Text codecs: encode_text, decode_text, split_lines
  let txt_src : @Stream.Channel[String, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    ["hel", "lo\r\nwor", "ld\n!"][:],
  )
  let lines_res = txt_src
    .encode_text()
    .decode_text(on_invalid=m => m)
    .split_lines()
    .run_collect()
  assert_eq(
    lines_res,
    @Concurrent.Outcome::Success((["hello", "world", "!"], ())),
  )

  // Lifecycle hooks: on_start, on_first, on_end, with_span
  let events : Array[String] = []
  let tracer = @Observe.Tracer::new()
  let hook_src : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [10, 20][:],
  )
  let hooked = hook_src
    .on_start(() => {
      events.push("start")
      @Concurrent.Outcome::Success(())
    })
    .on_first(x => {
      events.push("first:\{x}")
      @Concurrent.Outcome::Success(())
    })
    .on_end(() => {
      events.push("end")
      @Concurrent.Outcome::Success(())
    })
    .with_span(tracer, "channel-op")
  assert_eq(hooked.run_collect(), @Concurrent.Outcome::Success(([10, 20], ())))
  assert_eq(events, ["start", "first:10", "end"])

  // Runners
  let src : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [1, 2, 3, 4][:],
  )
  assert_eq(src.run_count(), @Concurrent.Outcome::Success(4))
  assert_eq(src.run_head(), @Concurrent.Outcome::Success(Some(1)))
  assert_eq(src.run_last(), @Concurrent.Outcome::Success(Some(4)))
  assert_eq(src.run_fold(0, (a, b) => a + b), @Concurrent.Outcome::Success(10))
  let visited : Array[Int32] = []
  assert_eq(
    src.run_for_each_while(x => {
      visited.push(x)
      @Concurrent.Outcome::Success(x < 2)
    }),
    @Concurrent.Outcome::Success(()),
  )
  assert_eq(visited, [1, 2])

  // Queue & PubSub array bridges
  let q : @State.Queue[Int32, String] = @State.Queue::bounded(16)
  let q_src : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [1, 2, 3][:],
  )
  assert_eq(q_src.to_queue(q.as_enqueue()), @Concurrent.Outcome::Success(()))
  let q_out : @Stream.Channel[Array[Int32], Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_queue_array(
    q.as_dequeue(),
    max_chunk_size=10,
  )
  assert_eq(
    q_out.run_collect(),
    @Concurrent.Outcome::Success(([[1, 2, 3]], ())),
  )

  let qa : @State.Queue[Array[Int32], String] = @State.Queue::bounded(8)
  let qa_src : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [10, 20, 30][:],
    chunk_size=2,
  )
  assert_eq(
    qa_src.to_queue_array(qa.as_enqueue()),
    @Concurrent.Outcome::Success(()),
  )
  let qa_out : @Stream.Channel[Array[Int32], Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_queue(
    qa.as_dequeue(),
  )
  assert_eq(
    qa_out.run_collect(),
    @Concurrent.Outcome::Success(([[10, 20], [30]], ())),
  )

  let ps : @State.BackpressurePubSub[Int32] = @State.BackpressurePubSub::bounded(
    16,
  )
  let sub = ps.subscribe()
  let ps_src : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_array(
    [5, 6, 7][:],
  )
  assert_eq(ps_src.to_pubsub(ps), @Concurrent.Outcome::Success(()))
  let ps_out : @Stream.Channel[Array[Int32], Unit, String, Unit, Unit, Unit] = @Stream.Channel::from_subscription_array(
    sub,
    max_chunk_size=10,
  )
  @async.with_task_group(group => {
    let reader = group.spawn(() => ps_out.run_collect())
    @async.pause()
    @async.pause()
    ignore(ps.shutdown())
    assert_eq(reader.wait(), @Concurrent.Outcome::Success(([[5, 6, 7]], ())))
  })
}

///|
async test "Channel v4: cancellation cleanup on Channel::never" {
  let cleaned : Ref[Bool] = { val: false, }
  let opened : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  let ch : @Stream.Channel[Int32, Unit, String, Unit, Unit, Unit] = @Stream.Channel::never()
    .on_start(() => {
      ignore(opened.succeed(()))
      @Concurrent.Outcome::Success(())
    })
    .on_exit(_exit => {
      cleaned.val = true
      Ok(())
    })
  let gate : @Async.Deferred[Unit, Unit] = @Async.Deferred::new()
  @async.with_task_group(group => {
    let task = group.spawn(allow_failure=true, () => {
      ignore(ch.interrupt_when(gate).run_drain())
    })
    ignore(opened.wait())
    ignore(gate.succeed(()))
    ignore(task.wait())
  })
  assert_true(cleaned.val)
}

///|
async test "Sink v4: from_transform, from_async_end, reduce*_array, take_while_filter*, map_end, map_leftover, catch_all" {
  let s123 : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3][:],
  )
  let s_tx = @Stream.Sink::from_transform((pull, _scope) => {
      let mut sum : Int32 = 0
      for ;; {
        match pull.next() {
          Emit(chunk) =>
            for x in chunk {
              sum = sum + x
            }
          End => return @Concurrent.Outcome::Success((sum, ([] : Array[Int32])))
          Halt(c) => return @Concurrent.Outcome::from_cause(c)
        }
      }
    })
    .ignore_leftover()
    .map_end((v, _leftover) => v * 2)
    .map_async_end((v, _leftover) => @Concurrent.Outcome::Success(v + 1))
  assert_eq(s123.run(s_tx), @Concurrent.Outcome::Success(13))

  let s12 : @Stream.Stream[Int32, String] = @Stream.Stream::from_view([1, 2][:])
  let s_end : @Stream.Sink[String, Int32, String] = @Stream.Sink::from_async_end(() => {
      @Concurrent.Outcome::Success(("done", [99]))
    },
  )
  assert_eq(s12.run(s_end), @Concurrent.Outcome::Success("done"))

  let empty_s : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  let s_left : @Stream.Sink[(Int32, Array[Int32]), Int32, String] = @Stream.Sink::succeed(
    (10, [1, 2, 3]),
  ).map_leftover(x => x * 10)
  assert_eq(
    empty_s.run(s_left),
    @Concurrent.Outcome::Success((10, [10, 20, 30])),
  )

  let s14 : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3, 4][:],
    chunk_size=2,
  )
  assert_eq(
    s14.run(
      @Stream.Sink::reduce_array(() => 0, (acc, chunk) => acc + chunk.length()),
    ),
    @Concurrent.Outcome::Success(4),
  )

  let s16 : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3, 4, 5, 6][:],
    chunk_size=2,
  )
  assert_eq(
    s16.run(
      @Stream.Sink::reduce_while_array(() => 0, acc => acc < 5, (acc, chunk) => {
        let mut s = acc
        for x in chunk {
          s = s + x
        }
        s
      }),
    ),
    @Concurrent.Outcome::Success(10),
  )

  let s25 : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [2, 3, 4, 5][:],
    chunk_size=2,
  )
  assert_eq(
    s25.run(
      @Stream.Sink::reduce_while_array_async(() => 0, acc => acc < 4, (
        acc,
        chunk,
      ) => {
        let mut s = acc
        for x in chunk {
          s = s + x
        }
        @Concurrent.Outcome::Success(s)
      }),
    ),
    @Concurrent.Outcome::Success(5),
  )

  let s_twf : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [2, 4, 5, 6][:],
  )
  assert_eq(
    s_twf.run(
      @Stream.Sink::take_while_filter(x => {
        if x % 2 == 0 {
          Some(x * 10)
        } else {
          None
        }
      }),
    ),
    @Concurrent.Outcome::Success([20, 40]),
  )
  assert_eq(
    s14.run(
      @Stream.Sink::take_while_filter_async(x => {
        if x < 3 {
          @Concurrent.Outcome::Success(Some(x + 100))
        } else {
          @Concurrent.Outcome::Success(None)
        }
      }),
    ),
    @Concurrent.Outcome::Success([101, 102]),
  )

  let failing_sink : @Stream.Sink[Int32, Int32, String] = @Stream.Sink::fail(
    "bad",
  )
  let recovered : @Stream.Sink[Int32, Int32, Int32] = failing_sink.catch_all(err => {
    if err == "bad" {
      @Stream.Sink::succeed(42)
    } else {
      @Stream.Sink::fail(1)
    }
  })
  let s12_i : @Stream.Stream[Int32, Int32] = @Stream.Stream::from_view(
    [1, 2][:],
  )
  assert_eq(s12_i.run(recovered), @Concurrent.Outcome::Success(42))
}

///|
async test "Stream v4: transform_pull_bracket, from_iterator_succeed, with_execution_plan, from_execution_plan" {
  let iter_s : @Stream.Stream[Int32, String] = @Stream.Stream::from_iterator_succeed(
    [10, 20, 30].iter(),
    chunk_size=2,
  )
  assert_eq(iter_s.run_collect(), @Concurrent.Outcome::Success([10, 20, 30]))

  let forked_closed : Ref[Bool] = { val: false, }
  let base_s : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 3][:],
  )
  let bracketed = base_s.transform_pull_bracket((up, _scope, forked, _group) => {
    ignore(
      forked.add_finalizer_or_run("stream-bracket", _exit => {
        forked_closed.val = true
        Ok(())
      }),
    )
    @Concurrent.Outcome::Success(
      @Stream.Pull::new(() => {
        match up.next() {
          Emit(chunk) => Emit(chunk.map(x => x * 2))
          End => End
          Halt(c) => Halt(c)
        }
      }),
    )
  })
  assert_eq(bracketed.run_collect(), @Concurrent.Outcome::Success([2, 4, 6]))
  assert_true(forked_closed.val)

  let plan_events : Array[String] = []
  let svc : @Layer.ServiceTag[String] = @Layer.ServiceTag::make("ep-source")
  let plan : @Resilience.ExecutionPlan[Unit, String] = @Resilience.ExecutionPlan::new(
    [
      @Resilience.PlanStep::provider(
        name="bad",
        layer=@Layer.Layer::succeed(svc, "bad"),
      ),
      @Resilience.PlanStep::provider(
        name="good",
        layer=@Layer.Layer::succeed(svc, "good"),
      ),
    ][:],
  )
  let res = @Stream.Stream::from_execution_plan(
    plan,
    (ctx, _meta) => {
      match ctx.get(svc) {
        Some("good") => @Stream.Stream::from_view([7, 8, 9][:])
        _ => @Stream.Stream::fail("down")
      }
    },
    on_event=ev => {
      match ev {
        Start(meta~) => plan_events.push("start:\{meta.step_name}")
        Success(meta~, ..) => plan_events.push("ok:\{meta.step_name}")
        Failure(meta~, ..) => plan_events.push("fail:\{meta.step_name}")
      }
    },
  ).run_collect()
  assert_eq(res, @Concurrent.Outcome::Success([7, 8, 9]))
  assert_eq(plan_events, ["start:bad", "fail:bad", "start:good", "ok:good"])

  // A partial stream does not fall back with prevent_fallback_on_partial_stream.
  let two_steps : @Resilience.ExecutionPlan[Unit, String] = @Resilience.ExecutionPlan::new(
    [
      @Resilience.PlanStep::provider(name="a"),
      @Resilience.PlanStep::provider(name="b"),
    ][:],
  )
  let partial : @Stream.Stream[Int32, String] = @Stream.Stream::succeed(1).concat(
    @Stream.Stream::fail("mid-fail"),
  )
  let no_fb = partial
    .with_execution_plan(two_steps, prevent_fallback_on_partial_stream=true)
    .run_collect()
  assert_eq(no_fb, @Concurrent.Outcome::Failure("mid-fail"))
  // Without it the second step reruns the stream from the start.
  let fb : @Stream.Stream[Int32, String] = @Stream.Stream::from_execution_plan(
    two_steps,
    (_ctx, meta) => {
      if meta.step_index == 0 {
        partial
      } else {
        @Stream.Stream::from_view([1, 2][:])
      }
    },
  )
  assert_eq(fb.run_collect(), @Concurrent.Outcome::Success([1, 1, 2]))

  // Retries rerun the stream and rebuild the step's layer for every attempt.
  let step1_tries : Ref[Int32] = { val: 0, }
  let builds : Ref[Int32] = { val: 0, }
  let releases : Ref[Int32] = { val: 0, }
  let counted : @Layer.Layer[String] = @Layer.Layer::scoped(
    svc,
    _ => {
      builds.val = builds.val + 1
      @Concurrent.Outcome::Success("svc\{builds.val}")
    },
    (_, _) => {
      releases.val = releases.val + 1
      Ok(())
    },
  )
  let retry_plan : @Resilience.ExecutionPlan[Unit, String] = @Resilience.ExecutionPlan::new(
    [
      @Resilience.PlanStep::provider(
        name="step1",
        layer=counted,
        max_attempts=2,
      ),
      @Resilience.PlanStep::provider(name="step2"),
    ][:],
  )
  let seen : Array[String] = []
  let stream_plan = @Stream.Stream::from_execution_plan(retry_plan, (ctx, meta) => {
    if meta.step_index == 0 {
      step1_tries.val = step1_tries.val + 1
      seen.push(ctx.get(svc).unwrap_or("?"))
      @Stream.Stream::fail("pull-err")
    } else {
      @Stream.Stream::from_view([100, 200][:])
    }
  })
  assert_eq(stream_plan.run_collect(), @Concurrent.Outcome::Success([100, 200]))
  assert_eq(step1_tries.val, 2)
  assert_eq(seen, ["svc1", "svc2"])
  assert_eq(builds.val, 2)
  assert_eq(releases.val, 2)
}

///|
async test "Pull v4: match_async (match_effect) handles Emit, End, and Halt" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_view([11, 22][:])
  let outcome = s.with_pull(pull => {
    let r1 : @Concurrent.Outcome[String, String] = pull.match_async(
      on_success=chunk => {
        let mut sum : Int32 = 0
        for x in chunk {
          sum = sum + x
        }
        @Concurrent.Outcome::Success("sum=\{sum}")
      },
      on_failure=_ => @Concurrent.Outcome::Success("fail"),
      on_done=() => @Concurrent.Outcome::Success("done"),
    )
    let r2 : @Concurrent.Outcome[String, String] = pull.match_effect(
      on_success=_ => @Concurrent.Outcome::Success("chunk"),
      on_failure=_ => @Concurrent.Outcome::Success("fail"),
      on_done=() => @Concurrent.Outcome::Success("done"),
    )
    match (r1, r2) {
      (Success(a), Success(b)) => @Concurrent.Outcome::Success("\{a}|\{b}")
      _ => @Concurrent.Outcome::Failure("unexpected")
    }
  })
  assert_eq(outcome, @Concurrent.Outcome::Success("sum=33|done"))

  let failing : @Stream.Stream[Int32, String] = @Stream.Stream::fail("err-x")
  let halted = failing.with_pull(pull => {
    let r : @Concurrent.Outcome[String, String] = pull.match_async(
      on_success=_ => @Concurrent.Outcome::Success("ok"),
      on_failure=cause => {
        match cause.find_fail() {
          Some(e) => @Concurrent.Outcome::Success("caught:\{e}")
          None => @Concurrent.Outcome::Success("other")
        }
      },
      on_done=() => @Concurrent.Outcome::Success("done"),
    )
    r
  })
  assert_eq(halted, @Concurrent.Outcome::Success("caught:err-x"))
}
