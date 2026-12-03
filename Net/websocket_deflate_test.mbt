///|
/// Decode with permessage-deflate negotiated; collect events until more
/// bytes are needed, the first violation as Err.
fn wsd_decode(
  input : Bytes,
  role~ : @Net.WebSocketRole = Client,
  deflate~ : @Net.WebSocketDeflate = @Net.WebSocketDeflate::new(),
  max_message_size~ : Int32 = 16777216,
  chop~ : Bool = false,
) -> Result[Array[@Net.WebSocketEvent], (Int32, String)] {
  let d = @Net.WebSocketDecoder::new(
    role~,
    max_message_size=Some(max_message_size),
    permessage_deflate=deflate,
  )
  let events : Array[@Net.WebSocketEvent] = []
  let step = if chop { 1 } else { input.length() }
  let mut off = 0
  while off < input.length() {
    let n = if off + step > input.length() {
      input.length() - off
    } else {
      step
    }
    d.feed(input[off:off + n])
    off = off + n
    for ;; {
      let next = d.next() catch {
        @Net.WebSocketProtocolError(code~, reason~) =>
          return Err((code, reason))
      }
      match next {
        Some(e) => events.push(e)
        None => break
      }
    }
  }
  Ok(events)
}

///|
/// An unmasked server frame.
fn wsd_s(
  opcode : @Net.WebSocketOpcode,
  payload : Bytes,
  fin~ : Bool = true,
  rsv~ : Int32 = 0,
) -> Bytes {
  @Net.WebSocketFrame::{ fin, rsv, opcode, payload, }.encode()
}

///|
test "permessage-deflate: RFC 7692 section 7.2.3 examples inflate" {
  // 7.2.3.1 "Hello" in one compressed frame
  assert_eq(
    wsd_decode(wsd_s(Text, ws_hex("f248cdc9c90700"), rsv=4)),
    Ok([Message(Text("Hello"))]),
  )
  // 7.2.3.1 the same message split into two frames (RSV1 on the first only)
  assert_eq(
    wsd_decode(
      ws_cat([
        wsd_s(Text, ws_hex("f248cd"), fin=false, rsv=4),
        wsd_s(Continuation, ws_hex("c9c90700")),
      ]),
    ),
    Ok([Message(Text("Hello"))]),
  )
  // 7.2.3.2 context takeover: the second "Hello" refers to the first
  assert_eq(
    wsd_decode(
      ws_cat([
        wsd_s(Text, ws_hex("f248cdc9c90700"), rsv=4),
        wsd_s(Text, ws_hex("f200110000"), rsv=4),
      ]),
    ),
    Ok([Message(Text("Hello")), Message(Text("Hello"))]),
  )
  // 7.2.3.3 a stored (uncompressed) DEFLATE block
  assert_eq(
    wsd_decode(
      wsd_s(
        Text,
        ws_hex("0005 00fa ff48656c6c6f00".replace_all(old=" ", new="")),
        rsv=4,
      ),
    ),
    Ok([Message(Text("Hello"))]),
  )
  // 7.2.3.4 a final block (BFINAL): the next message starts a new stream
  assert_eq(
    wsd_decode(
      ws_cat([
        wsd_s(Text, ws_hex("f348cdc9c90700"), rsv=4),
        wsd_s(Text, ws_hex("f248cdc9c90700"), rsv=4),
      ]),
    ),
    Ok([Message(Text("Hello")), Message(Text("Hello"))]),
  )
  // an uncompressed message between compressed ones does not touch the context
  assert_eq(
    wsd_decode(
      ws_cat([
        wsd_s(Text, ws_hex("f248cdc9c90700"), rsv=4),
        wsd_s(Binary, b"raw"),
        wsd_s(Text, ws_hex("f200110000"), rsv=4),
      ]),
      chop=true,
    ),
    Ok([Message(Text("Hello")), Message(Binary(b"raw")), Message(Text("Hello"))]),
  )
}

///|
test "permessage-deflate: Node zlib sync-flush streams inflate (context takeover and window bits 10)" {
  // Node 26 zlib.createDeflateRaw() + flush(Z_SYNC_FLUSH), tail stripped.
  let fox = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog."
  let ctx = [
    wsd_s(Text, ws_hex("f248cdc9c90700"), rsv=4),
    wsd_s(Text, ws_hex("f200110000"), rsv=4),
    wsd_s(
      Text,
      ws_hex(
        "0ac94855282ccd4cce56482aca2fcf5348cbaf50c82acd2d2856c82f4b2d5228014ae72456552aa4e4a7eb2990a21800",
      ),
      rsv=4,
    ),
    wsd_s(Text, ws_hex("ca38bc1268bc42f9e16d4539290a8f9ad67c98db320f00"), rsv=4),
  ]
  let expected : Array[@Net.WebSocketEvent] = [
    Message(Text("Hello")),
    Message(Text("Hello")),
    Message(Text(fox)),
    Message(Text("héllo wörld €𝄞")),
  ]
  assert_eq(wsd_decode(ws_cat(ctx)), Ok(expected))
  assert_eq(wsd_decode(ws_cat(ctx), chop=true), Ok(expected))
  // a fresh stream per message (the peer's no_context_takeover): reset after each
  let nc = ws_cat([
    wsd_s(Text, ws_hex("f248cdc9c90700"), rsv=4),
    wsd_s(Text, ws_hex("f248cdc9c90700"), rsv=4),
    wsd_s(
      Text,
      ws_hex(
        "0ac94855282ccd4cce56482aca2fcf5348cbaf50c82acd2d2856c82f4b2d5228014ae72456552aa4e4a7eb298490a01800",
      ),
      rsv=4,
    ),
  ])
  assert_eq(
    wsd_decode(
      nc,
      deflate=@Net.WebSocketDeflate::new(server_no_context_takeover=true),
    ),
    Ok([Message(Text("Hello")), Message(Text("Hello")), Message(Text(fox))]),
  )
}

///|
test "permessage-deflate: reserved bits, corrupt data, invalid UTF-8 and bombs fail the connection" {
  // RSV1 without the extension
  assert_eq(
    ws_code(ws_decode(ws_c(Text, ws_hex("f248cdc9c90700"), rsv=4))),
    1002,
  )
  // RSV1 on a continuation frame
  assert_eq(
    ws_code(
      wsd_decode(
        ws_cat([
          wsd_s(Text, ws_hex("f248cd"), fin=false, rsv=4),
          wsd_s(Continuation, ws_hex("c9c90700"), rsv=4),
        ]),
      ),
    ),
    1002,
  )
  // RSV1 on a control frame, RSV2 and RSV3
  assert_eq(ws_code(wsd_decode(wsd_s(Ping, b"", rsv=4))), 1002)
  assert_eq(ws_code(wsd_decode(wsd_s(Text, b"x", rsv=2))), 1002)
  assert_eq(ws_code(wsd_decode(wsd_s(Text, b"x", rsv=1))), 1002)
  // invalid DEFLATE data (reserved block type 3)
  assert_eq(ws_code(wsd_decode(wsd_s(Binary, b"\xff\xff\xff", rsv=4))), 1007)
  // inflates to invalid UTF-8 (a stored block holding C3 28)
  assert_eq(
    ws_code(wsd_decode(wsd_s(Text, ws_hex("000200fdffc328"), rsv=4))),
    1007,
  )
  // the same bytes in a binary message are fine
  assert_eq(
    wsd_decode(wsd_s(Binary, ws_hex("000200fdffc328"), rsv=4)),
    Ok([Message(Binary(b"\xc3\x28"))]),
  )
  // decompression bomb: 1 MiB of zeros in about 1 KiB, limit 64 KiB
  let zeros = Bytes::make(1048576, b'\x00')
  let bomb = @flate.deflate_all(zeros[:])
  assert_true(bomb.length() < 2048)
  let r = wsd_decode(wsd_s(Binary, bomb, rsv=4), max_message_size=65536)
  match r {
    Err((code, reason)) => {
      assert_eq(code, 1009)
      assert_true(reason.contains("inflated"))
    }
    _ => fail("expected a 1009 violation")
  }
  // within the limit it inflates
  assert_eq(
    wsd_decode(wsd_s(Binary, bomb, rsv=4), max_message_size=1048576),
    Ok([Message(Binary(zeros))]),
  )
}

///|
test "permessage-deflate: server negotiation picks the first acceptable offer" {
  let n = (s : String) => @Net.WebSocketDeflate::negotiate(s)
  assert_eq(n("permessage-deflate"), Some(@Net.WebSocketDeflate::new()))
  assert_eq(
    n("permessage-deflate; client_max_window_bits"),
    Some(@Net.WebSocketDeflate::new()),
  )
  assert_eq(
    n(
      "x-webkit-deflate-frame, permessage-deflate; server_no_context_takeover; client_no_context_takeover",
    ),
    Some(
      @Net.WebSocketDeflate::new(
        server_no_context_takeover=true,
        client_no_context_takeover=true,
      ),
    ),
  )
  // a smaller server window cannot be honoured: the next offer wins
  assert_eq(
    n(
      "permessage-deflate; server_max_window_bits=10, permessage-deflate; client_max_window_bits=\"12\"",
    ),
    Some(@Net.WebSocketDeflate::new()),
  )
  assert_eq(
    n("permessage-deflate; server_max_window_bits=15"),
    Some(@Net.WebSocketDeflate::new()),
  )
  // declined: unknown, repeated, bad values, malformed headers
  assert_eq(n("permessage-deflate; foo"), None)
  assert_eq(
    n(
      "permessage-deflate; server_no_context_takeover; server_no_context_takeover",
    ),
    None,
  )
  assert_eq(n("permessage-deflate; server_max_window_bits"), None)
  assert_eq(n("permessage-deflate; server_max_window_bits=16"), None)
  assert_eq(n("permessage-deflate; client_max_window_bits=7"), None)
  assert_eq(n("permessage-deflate; server_no_context_takeover=1"), None)
  assert_eq(n("permessage-deflate; client_max_window_bits=\"1 0\""), None)
  assert_eq(n("permessage-deflate;"), None)
  assert_eq(n("x-other"), None)
  assert_eq(n(""), None)
  // header rendering
  assert_eq(@Net.WebSocketDeflate::new().to_header(), "permessage-deflate")
  assert_eq(
    @Net.WebSocketDeflate::new(
      server_no_context_takeover=true,
      client_max_window_bits=10,
    ).to_header(),
    "permessage-deflate; server_no_context_takeover; client_max_window_bits=10",
  )
  // the handshake carries the response header
  let hs = @Net.WebSocketHandshake::validate(
    "GET",
    [
      ("Host", "h"),
      ("Upgrade", "websocket"),
      ("Connection", "Upgrade"),
      ("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ=="),
      ("Sec-WebSocket-Version", "13"),
      ("Sec-WebSocket-Extensions", "permessage-deflate; client_max_window_bits"),
    ],
    permessage_deflate=true,
  )
  assert_eq(hs.deflate, Some(@Net.WebSocketDeflate::new()))
  assert_eq(
    hs.response_headers()[3],
    ("Sec-WebSocket-Extensions", "permessage-deflate"),
  )
}

///|
test "permessage-deflate: client validates the server's response" {
  let offer = Some(@Net.WebSocketDeflate::new())
  let ok = (o : @Net.WebSocketDeflate?, s : String?) => {
    @Net.WebSocketDeflate::accept_response(o, s)
  }
  assert_eq(ok(offer, None), Ok(None))
  assert_eq(ok(None, None), Ok(None))
  assert_eq(ok(offer, Some("permessage-deflate")), Ok(offer))
  assert_eq(
    ok(
      offer,
      Some(
        "permessage-deflate; server_no_context_takeover; client_no_context_takeover; server_max_window_bits=12",
      ),
    ),
    Ok(
      Some(
        @Net.WebSocketDeflate::new(
          server_no_context_takeover=true,
          client_no_context_takeover=true,
          server_max_window_bits=12,
        ),
      ),
    ),
  )
  // failures
  assert_true(ok(None, Some("permessage-deflate")) is Err(_))
  assert_true(ok(offer, Some("x-other")) is Err(_))
  assert_true(
    ok(offer, Some("permessage-deflate, permessage-deflate")) is Err(_),
  )
  assert_true(
    ok(offer, Some("permessage-deflate; client_max_window_bits=10")) is Err(_),
  )
  assert_true(ok(offer, Some("permessage-deflate; bogus")) is Err(_))
  assert_true(
    ok(offer, Some("permessage-deflate; server_max_window_bits")) is Err(_),
  )
  assert_true(ok(offer, Some("permessage-deflate;;")) is Err(_))
  // an offer with server_no_context_takeover must be answered with it
  assert_true(
    ok(
      Some(@Net.WebSocketDeflate::new(server_no_context_takeover=true)),
      Some("permessage-deflate"),
    )
    is Err(_),
  )
  // an offer that allows a smaller client window accepts the server's limit
  assert_eq(
    ok(
      Some(@Net.WebSocketDeflate::new(client_max_window_bits=12)),
      Some("permessage-deflate; client_max_window_bits=10"),
    ),
    Ok(Some(@Net.WebSocketDeflate::new(client_max_window_bits=10))),
  )
}
