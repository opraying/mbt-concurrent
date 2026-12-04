///|
fn[A, E] expect_ok(out : @Concurrent.Outcome[A, E]) -> A raise {
  match out {
    Success(v) => v
    _ => fail("expected Success outcome")
  }
}

///|
async test "Net/Socket::pair bidirectional read/write, string helpers, and writer" {
  let (a, b) = @Net.Socket::pair()
  assert_false(a.is_closed())
  assert_true(a.remote_address() is Some(_))

  let _ = expect_ok(a.write_string("hello"))
  let _ = expect_ok(b.write_string("world"))
  assert_eq(expect_ok(b.read_string()), Some("hello"))
  assert_eq(expect_ok(a.read_string()), Some("world"))

  let writer = a.writer()
  let _ = expect_ok(writer(Some(b"chunk-1")))
  let _ = expect_ok(writer(None))
  assert_eq(expect_ok(b.read()), Some(b"chunk-1"))
  assert_eq(expect_ok(b.read()), None)
  a.close()
  b.close()
  assert_true(a.is_closed())
  assert_true(b.is_closed())
}

///|
async test "Net/Socket Stream and Sink adapters over loopback pair" {
  let (client, server) = @Net.Socket::pair()
  let received : Ref[Array[Bytes]] = { val: [], }

  @async.with_task_group(tg => {
    tg.spawn_bg(() => {
      let chunks : Array[Bytes] = [b"one-", b"two-", b"three"]
      let src : @Stream.Stream[Bytes, @Net.SocketError] = @Stream.Stream::from_view(
        chunks[:],
      )
      ignore(src.run(client.to_sink()))
    })
    let out = expect_ok(server.to_stream().run_collect())
    received.val = out
  })

  assert_eq(received.val, [b"one-", b"two-", b"three"])
  assert_true(server.is_closed())
}

///|
async test "Net/Socket::run cancellation closes socket cleanly" {
  let (a, b) = @Net.Socket::pair()
  let seen : Ref[Array[String]] = { val: [], }

  @async.with_task_group(tg => {
    let reader = tg.spawn(no_wait=true, allow_failure=true, () => {
      ignore(
        a.run_string(s => {
          seen.val.push(s)
          Success(())
        }),
      )
    })
    let _ = expect_ok(b.write_string("ping"))
    let _ = @Async.sleep(@Concurrent.Duration::millis(10L))
    reader.cancel()
  })

  assert_eq(seen.val, ["ping"])
  assert_true(a.is_closed())
  b.close()
}

///|
test "Net/SocketAddress, errors, and Layer ServiceTags" {
  let addr = @Net.SocketAddress::make("127.0.0.1", 8080)
  assert_eq(addr.to_string(), "127.0.0.1:8080")
  let v6 = @Net.SocketAddress::make("::1", 443)
  assert_eq(v6.to_string(), "[::1]:443")
  let err : @Net.SocketError = OpenError("refused")
  assert_eq(err.message(), "An error occurred during Open")
  assert_true("\{err}".contains("refused"))
  let (a, b) = @Net.Socket::pair()
  let ctx = @Layer.Context::empty().add(@Net.Socket::tag(), a)
  assert_true(ctx.has(@Net.Socket::tag()))
  a.close()
  b.close()
}
