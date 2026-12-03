///|
/// Compress `msgs` with the sending half of `params` (client role) and
/// decode them with a server decoder; returns the decoded texts.
fn wsd_round_trip(
  params : WebSocketDeflate,
  msgs : Array[String],
) -> Array[String] raise {
  let d = WsDeflater::for_role(params, Client).unwrap()
  let dec = WebSocketDecoder::new(role=Server, permessage_deflate=params)
  let out = []
  for m in msgs {
    let c = d.compress(@utf8.encode(m)[:])
    dec.feed(
      WebSocketFrame::{ fin: true, rsv: 4, opcode: Text, payload: c, }.encode(
        mask_key=b"\x01\x02\x03\x04",
      ),
    )
    guard dec.next() is Some(Message(Text(t))) else { fail("no message") }
    out.push(t)
  }
  out
}

///|
test "permessage-deflate compressor: RFC 7692 vectors and round trips" {
  // the first "Hello" is byte-for-byte the RFC 7692 7.2.3.1 example
  let d = WsDeflater::for_role(WebSocketDeflate::new(), Client).unwrap()
  assert_eq(d.compress(b"Hello"[:]), b"\xf2\x48\xcd\xc9\xc9\x07\x00")
  // the second one refers back to the first (context takeover): shorter
  assert_true(d.compress(b"Hello"[:]).length() < 7)
  // an empty message is the empty stored block of 7.2.3.6
  assert_eq(d.compress(b""[:]), b"\x00")
  // without context takeover every message compresses the same
  let nc = WsDeflater::for_role(
    WebSocketDeflate::new(client_no_context_takeover=true),
    Client,
  ).unwrap()
  assert_eq(nc.compress(b"Hello"[:]), b"\xf2\x48\xcd\xc9\xc9\x07\x00")
  assert_eq(nc.compress(b"Hello"[:]), b"\xf2\x48\xcd\xc9\xc9\x07\x00")
  // a window below 15 bits cannot be honoured: no compressor, plain messages
  assert_true(
    WsDeflater::for_role(
      WebSocketDeflate::new(client_max_window_bits=10),
      Client,
    )
    is None,
  )
  assert_true(
    WsDeflater::for_role(
      WebSocketDeflate::new(client_max_window_bits=10),
      Server,
    )
    is Some(_),
  )
  let fox = "The quick brown fox jumps over the lazy dog. "
  let mut long = ""
  for i in 0..<400 {
    long = long + fox + i.to_string()
  }
  let msgs = ["Hello", "Hello", long, "", "héllo wörld €𝄞", long, "", ""]
  assert_eq(wsd_round_trip(WebSocketDeflate::new(), msgs), msgs)
  assert_eq(
    wsd_round_trip(
      WebSocketDeflate::new(
        client_no_context_takeover=true,
        server_no_context_takeover=true,
      ),
      msgs,
    ),
    msgs,
  )
}
