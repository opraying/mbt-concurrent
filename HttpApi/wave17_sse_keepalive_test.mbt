///|
async test "HttpApi StreamSse: sse_keep_alive metadata defaults to None and preserves across with_headers" {
  let plain = @HttpApi.HttpApiSchema::as_stream_sse(@Schema.Schema::string())
  assert_eq(plain.sse_keep_alive(), None)
  let with_ka = @HttpApi.HttpApiSchema::as_stream_sse(
    @Schema.Schema::string(),
    keep_alive=@Concurrent.Duration::seconds(15L),
  )
  assert_eq(with_ka.sse_keep_alive(), Some(@Concurrent.Duration::seconds(15L)))
  let hdr_schema = @Schema.Schema::record(@Schema.Schema::string())
  let wrapped = with_ka.with_headers(hdr_schema)
  assert_eq(wrapped.sse_keep_alive(), Some(@Concurrent.Duration::seconds(15L)))
}

///|
async test "HttpApi StreamSse: keep_alive emits : keepalive comments while idle and halts cleanly when source ends" {
  let sse = @HttpApi.HttpApiSchema::as_stream_sse(
    @Schema.Schema::string(),
    keep_alive=@Concurrent.Duration::millis(20L),
  )
  let slow_items : @Stream.Stream[String, String] = @Stream.Stream::from_pull((
    _scope,
    _group,
  ) => {
    let step : Ref[Int32] = { val: 0, }
    @Stream.Pull::new(async fn() {
      let cur = step.val
      step.val = cur + 1
      match cur {
        0 => @Stream.PullStep::Emit(["first"])
        1 => {
          @async.sleep(75)
          @Stream.PullStep::Emit(["second"])
        }
        _ => @Stream.PullStep::End
      }
    })
  })
  let encoded = sse.encode_sse_stream(slow_items)
  match encoded.run_collect() {
    Success(chunks) => {
      let mut keep_alive_count = 0
      let mut saw_first = false
      let mut saw_second = false
      for chunk in chunks {
        let s = @utf8.decode_lossy(chunk[:])
        if s == ": keepalive\n\n" {
          keep_alive_count = keep_alive_count + 1
        }
        if s.contains("\"first\"") {
          saw_first = true
        }
        if s.contains("\"second\"") {
          saw_second = true
        }
      }
      assert_true(saw_first)
      assert_true(saw_second)
      assert_true(keep_alive_count >= 1)
    }
    other =>
      fail(
        "expected Success collecting keep_alive SSE stream, got: \{@debug.to_string(other)}",
      )
  }
}

///|
async test "HttpApi StreamSse: keep_alive stream stops cleanly on cancellation without leaking fibers" {
  let sse = @HttpApi.HttpApiSchema::as_stream_sse(
    @Schema.Schema::string(),
    keep_alive=@Concurrent.Duration::millis(15L),
  )
  let forever_idle : @Stream.Stream[String, String] = @Stream.Stream::from_pull((
      _scope,
      _group,
    ) => {
      @Stream.Pull::new(async fn() {
        @async.sleep(10_000)
        @Stream.PullStep::End
      })
    },
  )
  let encoded = sse.encode_sse_stream(forever_idle).take(2)
  match encoded.run_collect() {
    Success(chunks) => {
      assert_eq(chunks.length(), 2)
      for c in chunks {
        assert_eq(@utf8.decode_lossy(c[:]), ": keepalive\n\n")
      }
    }
    other =>
      fail(
        "expected Success taking 2 keepalive frames, got: \{@debug.to_string(other)}",
      )
  }
}
