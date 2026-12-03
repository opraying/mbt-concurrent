///|
fn[A] da_ok(v : A) -> @Concurrent.Outcome[A, String] {
  @Concurrent.Outcome::Success(v)
}

///|
fn da_res(
  name : String,
  log : Array[String],
  open : Ref[Int32],
  max_open : Ref[Int32],
) -> @Stream.Stream[String, String] {
  @Stream.Stream::scoped_acquire_release(
    () => {
      log.push("acq " + name)
      open.val += 1
      if open.val > max_open.val {
        max_open.val = open.val
      }
      @Concurrent.Outcome::Success(name)
    },
    (_r, _ex) => {
      log.push("rel " + name)
      open.val -= 1
      Ok(())
    },
  )
}

///|
async test "deep audit flat_map releases each inner before next" {
  let log = []
  let open : Ref[Int32] = { val: 0, }
  let max_open : Ref[Int32] = { val: 0, }
  let s : @Stream.Stream[String, String] = @Stream.Stream::from_view(
    ["a", "b", "c"][:],
    chunk_size=1,
  ).flat_map(n => da_res(n, log, open, max_open))
  assert_eq(s.run_collect(), da_ok(["a", "b", "c"]))
  assert_eq(max_open.val, 1)
  assert_eq(open.val, 0)
}

///|
async test "deep audit take finalizer on infinite" {
  let log = []
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::iterate(0, x => x + 1).ensuring(() => {
      log.push("fin")
    },
  )
  assert_eq(s.take(3).run_collect(), da_ok([0, 1, 2]))
  assert_eq(log, ["fin"])
  assert_eq(s.run_head(), da_ok(Some(0)))
  assert_eq(log, ["fin", "fin"])
}

///|
async test "deep audit merge failure runs finalizers" {
  let log = []
  let l : @Stream.Stream[Int32, String] = @Stream.Stream::never().ensuring(() => {
    log.push("left")
  })
  let r : @Stream.Stream[Int32, String] = @Stream.Stream::fail("boom")
  assert_eq(l.merge(r).run_collect(), @Concurrent.Outcome::Failure("boom"))
  assert_eq(log, ["left"])
}

///|
async test "deep audit flat_map_concurrent bound" {
  let open : Ref[Int32] = { val: 0, }
  let max_open : Ref[Int32] = { val: 0, }
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    0,
    10,
    chunk_size=1,
  ).flat_map_concurrent(
    i => {
      @Stream.Stream::from_async(() => {
        open.val += 1
        if open.val > max_open.val {
          max_open.val = open.val
        }
        @async.sleep(1)
        open.val -= 1
        @Concurrent.Outcome::Success(i)
      })
    },
    max_concurrency=3,
  )
  match s.run_collect() {
    Success(xs) => {
      xs.sort()
      assert_eq(xs, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9])
    }
    other => fail("\{other}")
  }
  assert_true(max_open.val <= 3)
  assert_true(max_open.val >= 2)
}

///|
async test "deep audit sliding" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    1,
    6,
    chunk_size=1,
  )
  assert_eq(s.sliding(3, step=2).run_collect(), da_ok([[1, 2, 3], [3, 4, 5]]))
  let s4 : @Stream.Stream[Int32, String] = @Stream.Stream::range(1, 5)
  assert_eq(s4.sliding(3, step=2).run_collect(), da_ok([[1, 2, 3], [3, 4]]))
  let s2 : @Stream.Stream[Int32, String] = @Stream.Stream::range(1, 3)
  assert_eq(s2.sliding(3).run_collect(), da_ok([[1, 2]]))
  let f : @Stream.Stream[Int32, String] = @Stream.Stream::range(1, 5).concat(
    @Stream.Stream::fail("x"),
  )
  let got : Array[Array[Int32]] = []
  let r = f
    .sliding(3, step=2)
    .run_for_each(w => {
      got.push(w)
      @Concurrent.Outcome::Success(())
    })
  assert_eq(r, @Concurrent.Outcome::Failure("x"))
  assert_eq(got, [[1, 2, 3], [3, 4]])
  let exact : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    1,
    6,
    chunk_size=1,
  )
  assert_eq(
    exact.sliding(3, step=2).run_collect(),
    da_ok([[1, 2, 3], [3, 4, 5]]),
  )
  assert_eq(
    exact.sliding(2).run_collect(),
    da_ok([[1, 2], [2, 3], [3, 4], [4, 5]]),
  )
  let s5 : @Stream.Stream[Int32, String] = @Stream.Stream::range(1, 6)
  assert_eq(s5.sliding(2, step=3).run_collect(), da_ok([[1, 2], [4, 5]]))
}

///|
async test "deep audit take_right drop_right" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    1,
    8,
    chunk_size=3,
  )
  assert_eq(s.take_right(3).run_collect(), da_ok([5, 6, 7]))
  assert_eq(s.drop_right(3).run_collect(), da_ok([1, 2, 3, 4]))
  assert_eq(s.take_right(0).run_collect(), da_ok([]))
  assert_eq(s.drop_right(0).run_collect(), da_ok([1, 2, 3, 4, 5, 6, 7]))
  assert_eq(s.drop_right(100).run_collect(), da_ok([]))
}

///|
async test "deep audit grouped / rechunk edge" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    1,
    6,
    chunk_size=2,
  )
  assert_eq(s.grouped(2).run_collect(), da_ok([[1, 2], [3, 4], [5]]))
  assert_eq(s.rechunk(0).run_collect(), da_ok([1, 2, 3, 4, 5]))
  assert_eq(s.grouped(0).run_collect().is_success(), true)
}

///|
async test "deep audit split_lines crlf across chunks" {
  let s : @Stream.Stream[String, String] = @Stream.Stream::from_view(
    ["a\r", "\nb\n", "\r\nc", "\r"][:],
    chunk_size=1,
  )
  assert_eq(s.split_lines().run_collect(), da_ok(["a", "b", "", "c"]))
}

///|
async test "deep audit decode utf8 one byte at a time" {
  let bytes = @utf8.encode("héllo, 世界 🎉")
  let chunks : Array[Bytes] = []
  for b in bytes {
    chunks.push(Bytes::from_array([b]))
  }
  let s : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
    chunks[:],
    chunk_size=1,
  )
  match s.decode_utf8(on_invalid=m => m).mk_string() {
    Success(str) => assert_eq(str, "héllo, 世界 🎉")
    other => fail("\{other}")
  }
}

///|
async test "deep audit gzip roundtrip one byte at a time" {
  let text = "hello hello hello world, the quick brown fox jumps over the lazy dog"
  let bytes = @utf8.encode(text)
  let chunks : Array[Bytes] = []
  for b in bytes {
    chunks.push(Bytes::from_array([b]))
  }
  let s : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
    chunks[:],
    chunk_size=1,
  )
  let gz = match s.compress_gzip().mk_bytes() {
    Success(b) => b
    other => fail("\{other}")
  }
  let gzchunks : Array[Bytes] = []
  for b in gz {
    gzchunks.push(Bytes::from_array([b]))
  }
  let back : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
    gzchunks[:],
    chunk_size=1,
  )
  match
    back
    .decompress_gzip(on_invalid=m => m)
    .decode_utf8(on_invalid=m => m)
    .mk_string() {
    Success(str) => assert_eq(str, text)
    other => fail("\{other}")
  }
  for kind in 0..<2 {
    let src : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
      chunks[:],
      chunk_size=1,
    )
    let comp = if kind == 0 {
      src.compress_deflate()
    } else {
      src.compress_zlib()
    }
    let c = match comp.mk_bytes() {
      Success(b) => b
      other => fail("\{other}")
    }
    let cc : Array[Bytes] = []
    for b in c {
      cc.push(Bytes::from_array([b]))
    }
    let d : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
      cc[:],
      chunk_size=1,
    )
    let dec = if kind == 0 {
      d.decompress_deflate(on_invalid=m => m)
    } else {
      d.decompress_zlib(on_invalid=m => m)
    }
    match dec.decode_utf8(on_invalid=m => m).mk_string() {
      Success(str) => assert_eq(str, text)
      other => fail("\{other}")
    }
  }
}

///|
async test "deep audit truncated gzip fails" {
  let bytes = @utf8.encode("hello world hello world")
  let s : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view([bytes][:])
  let gz = match s.compress_gzip().mk_bytes() {
    Success(b) => b
    other => fail("\{other}")
  }
  let trunc = gz[0:gz.length() - 5].to_owned()
  let back : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
    [trunc][:],
  )
  assert_true(back.decompress_gzip(on_invalid=m => m).mk_bytes() is Failure(_))
  let garbage : @Stream.Stream[Bytes, String] = @Stream.Stream::from_view(
    [b"not gzip at all"][:],
  )
  assert_true(
    garbage.decompress_gzip(on_invalid=m => m).mk_bytes() is Failure(_),
  )
}

///|
async test "deep audit ndjson split" {
  let s : @Stream.Stream[String, String] = @Stream.Stream::from_view(
    ["{\"a\":", "1}\n{\"b\"", ":2}\n", "3"][:],
    chunk_size=1,
  )
  match s.ndjson_decode(on_invalid=m => m).run_collect() {
    Success(xs) => assert_eq(xs.length(), 3)
    other => fail("\{other}")
  }
}

///|
async test "deep audit zip_with_previous_and_next" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    1,
    4,
    chunk_size=1,
  )
  assert_eq(
    s.zip_with_previous_and_next().run_collect(),
    da_ok([(None, 1, Some(2)), (Some(1), 2, Some(3)), (Some(2), 3, None)]),
  )
  assert_eq(
    s.zip_with_next().run_collect(),
    da_ok([(1, Some(2)), (2, Some(3)), (3, None)]),
  )
}

///|
async test "deep audit transduce take" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    1,
    6,
    chunk_size=2,
  )
  assert_eq(
    s.transduce(@Stream.Sink::take(2)).run_collect(),
    da_ok([[1, 2], [3, 4], [5]]),
  )
  let s1 : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    1,
    6,
    chunk_size=5,
  )
  assert_eq(
    s1.aggregate(@Stream.Sink::take(2)).run_collect().is_success(),
    true,
  )
  assert_eq(s1.run(@Stream.Sink::take(2)), da_ok([1, 2]))
  let e : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  // Effect: the run that sees the end of an empty stream still emits.
  assert_eq(e.transduce(@Stream.Sink::take(2)).run_collect(), da_ok([[]]))
}

///|
async test "deep audit intersperse affixes" {
  let s : @Stream.Stream[String, String] = @Stream.Stream::from_view(
    ["a", "b"][:],
  )
  assert_eq(
    s.intersperse_affixes(start="[", middle=",", end="]").run_collect(),
    da_ok(["[", "a", ",", "b", "]"]),
  )
  let e : @Stream.Stream[String, String] = @Stream.Stream::empty()
  assert_eq(
    e.intersperse_affixes(start="[", middle=",", end="]").run_collect(),
    da_ok(["[", "]"]),
  )
  assert_eq(s.intersperse(",").run_collect(), da_ok(["a", ",", "b"]))
}

///|
async test "deep audit timeout cancels never and runs finalizer" {
  let log = []
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::never().ensuring(() => {
    log.push("fin")
  })
  let r = @async.with_timeout_opt(200, () => s.run_collect())
  assert_true(r is (None | Some(Interrupted(_))))
  assert_eq(log, ["fin"])
}

///|
async test "deep audit broadcast" {
  let scope = @Async.AsyncScope::new()
  let res : Array[@Concurrent.Outcome[Array[Int32], String]] = []
  @async.with_task_group(group => {
    let src : @Stream.Stream[Int32, String] = @Stream.Stream::range(
      0,
      20,
      chunk_size=3,
    )
    let outs = src.broadcast(2, scope, group, buffer_size=4)
    let t1 = group.spawn(() => outs[0].run_collect())
    let t2 = group.spawn(() => outs[1].run_collect())
    res.push(t1.wait())
    res.push(t2.wait())
    ignore(scope.close_sequential(Succeeded, 1000))
  })
  let all = Array::makei(20, i => i)
  assert_eq(res, [da_ok(all), da_ok(all)])
}

///|
async test "deep audit group_by_key" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    0,
    10,
    chunk_size=3,
  )
  match
    s.group_by_key(x => x % 3, (k, sub) => sub.map(v => (k, v))).run_collect() {
    Success(xs) => {
      xs.sort()
      assert_eq(xs.length(), 10)
    }
    other => fail("\{other}")
  }
}

///|
async test "deep audit merge_halt" {
  let l : @Stream.Stream[Int32, String] = @Stream.Stream::from_view([1][:])
  let r : @Stream.Stream[Int32, String] = @Stream.Stream::never()
  assert_eq(l.merge_halt(r, halt_strategy=Left).run_collect(), da_ok([1]))
  assert_eq(r.merge_halt(l, halt_strategy=Right).run_collect(), da_ok([1]))
  assert_eq(l.merge_halt(r, halt_strategy=Either).run_collect(), da_ok([1]))
}

///|
async test "deep audit catch_all after partial" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_view([1, 2][:]).concat(
    @Stream.Stream::fail("x"),
  )
  assert_eq(
    s
    .catch_all(e => @Stream.Stream::succeed(if e == "x" { 9 } else { 0 }))
    .run_collect(),
    da_ok([1, 2, 9]),
  )
}

///|
async test "deep audit zip finalizers" {
  let log = []
  let l : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    0,
    100,
    chunk_size=1,
  ).ensuring(() => log.push("l"))
  let r : @Stream.Stream[Int32, String] = @Stream.Stream::range(0, 2).ensuring(() => {
    log.push("r")
  })
  assert_eq(l.zip(r).run_collect(), da_ok([(0, 0), (1, 1)]))
  log.sort()
  assert_eq(log, ["l", "r"])
}

///|
async test "deep audit buffer preserves then fails" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    0,
    5,
    chunk_size=1,
  ).concat(@Stream.Stream::fail("e"))
  let out : Array[Int32] = []
  let r = s
    .buffer(2)
    .run_for_each(x => {
      out.push(x)
      @Concurrent.Outcome::Success(())
    })
  assert_eq(r, @Concurrent.Outcome::Failure("e"))
  assert_eq(out, [0, 1, 2, 3, 4])
}

///|
async test "deep audit map_async concurrency ordered error finalizer" {
  let log = []
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    0,
    10,
    chunk_size=1,
  ).ensuring(() => log.push("up"))
  let r = s
    .map_async(
      i => {
        @async.sleep(1)
        if i == 4 {
          @Concurrent.Outcome::Failure("bad4")
        } else {
          @Concurrent.Outcome::Success(i)
        }
      },
      max_concurrency=3,
    )
    .run_collect()
  assert_eq(r, @Concurrent.Outcome::Failure("bad4"))
  assert_eq(log, ["up"])
  let ok = s
    .map_async(
      i => {
        @async.sleep(10 - i)
        @Concurrent.Outcome::Success(i * 2)
      },
      max_concurrency=4,
    )
    .run_collect()
  assert_eq(ok, da_ok([0, 2, 4, 6, 8, 10, 12, 14, 16, 18]))
}

///|
async test "deep audit switch_map" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(
    0,
    3,
    chunk_size=1,
  )
  match s.switch_map(i => @Stream.Stream::succeed(i)).run_collect() {
    Success(xs) => assert_true(xs.length() >= 1 && xs[xs.length() - 1] == 2)
    other => fail("\{other}")
  }
}

///|
async test "deep audit changes / dedupe" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 1, 2, 2, 1, 3, 3][:],
    chunk_size=2,
  )
  assert_eq(s.changes().run_collect(), da_ok([1, 2, 1, 3]))
}

///|
async test "deep audit interleave" {
  let a : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 3, 5, 7][:],
    chunk_size=3,
  )
  let b : @Stream.Stream[Int32, String] = @Stream.Stream::from_view([2, 4][:])
  assert_eq(a.interleave(b).run_collect(), da_ok([1, 2, 3, 4, 5, 7]))
}

///|
async test "deep audit cross" {
  let a : @Stream.Stream[Int32, String] = @Stream.Stream::from_view([1, 2][:])
  let b : @Stream.Stream[String, String] = @Stream.Stream::from_view(
    ["x", "y"][:],
  )
  assert_eq(
    a.cross(b).run_collect(),
    da_ok([(1, "x"), (1, "y"), (2, "x"), (2, "y")]),
  )
}

///|
async test "deep audit scan / map_accum" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::range(1, 4)
  assert_eq(s.scan(0, (a, b) => a + b).run_collect(), da_ok([0, 1, 3, 6]))
  let e : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  assert_eq(e.scan(0, (a, b) => a + b).run_collect(), da_ok([0]))
}

///|
async test "deep audit split / group_adjacent_by" {
  let s : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 2, 0, 3, 0, 0, 4][:],
    chunk_size=2,
  )
  assert_eq(s.split(x => x == 0).run_collect(), da_ok([[1, 2], [3], [4]]))
  let g : @Stream.Stream[Int32, String] = @Stream.Stream::from_view(
    [1, 1, 2, 3, 3][:],
    chunk_size=2,
  )
  assert_eq(
    g.group_adjacent_by(x => x).run_collect(),
    da_ok([(1, [1, 1]), (2, [2]), (3, [3, 3])]),
  )
}

///|
async test "deep audit or_else_if_empty, when" {
  let e : @Stream.Stream[Int32, String] = @Stream.Stream::empty()
  assert_eq(
    e.or_else_if_empty(() => @Stream.Stream::succeed(5)).run_collect(),
    da_ok([5]),
  )
}
