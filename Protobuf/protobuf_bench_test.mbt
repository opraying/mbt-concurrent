// Benchmarks for `moon bench --target native`: numbers only, no timing
// assertions. They compile on every target and run only under `moon bench`.

///|
fn bench_message(i : Int32) -> @Protobuf.ProtobufMessage {
  @Protobuf.ProtobufMessage::of([
    ("name", String("user-\{i}")),
    ("value", Int(i * 7 - 3)),
    (
      "child",
      Message(
        @Protobuf.ProtobufMessage::of([("name", String("c")), ("value", Int(i))]),
      ),
    ),
  ])
}

///|
test "bench encode and decode 10k small messages" (it : @bench.T) {
  let d = golden_message("golden.Nested")
  let messages = Array::makei(10_000, bench_message)
  it.bench(name="encode 10k Nested", fn() {
    for m in messages {
      it.keep(m.encode(d) catch { _ => panic() })
    }
  })
  let encoded = messages.map(m => m.encode(d) catch { _ => panic() })
  it.bench(name="decode 10k Nested", fn() {
    for b in encoded {
      it.keep(@Protobuf.ProtobufMessage::decode(d, b) catch { _ => panic() })
    }
  })
  it.bench(name="writer+reader 10k raw Nested", fn() {
    let w = @Protobuf.ProtobufWriter::make()
    for i in 0..<10_000 {
      w.tag(1, Len)
      w.string("user")
      w.tag(2, Varint)
      w.int32(i)
      let bytes = w.finish()
      let r = @Protobuf.ProtobufReader::make(bytes)
      while !r.is_done() {
        let tag = r.tag() catch { _ => panic() }
        r.skip(tag) catch {
          _ => panic()
        }
      }
    }
  })
}
